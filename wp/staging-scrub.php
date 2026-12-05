<?php
/**
 * Scrubs personal data from a staging copy of a WordPress site.
 *
 * Run through WP-CLI:
 *   wp eval-file staging-scrub.php dry               Counts what would change. Changes nothing; safe anywhere.
 *   wp eval-file staging-scrub.php counts            The same counts as key, tab, number lines (for stageup's tables).
 *   wp eval-file staging-scrub.php run <domain>      Scrubs. Refuses unless the site is a staging site.
 *
 * Administrators are never changed. Non-admin users and WooCommerce orders are anonymised so the
 * site still looks real; Gravity Forms, Flamingo and WPForms entries are deleted.
 * Needs WordPress 6.2 or later (the %i identifier placeholder).
 * Called by stageup and pushstage in ~/dotfiles/shell.
 *
 * @package DMC
 */

global $wpdb;

$dmc_mode   = $args[0] ?? 'dry';
$dmc_domain = $args[1] ?? 'dmctest.com.au';
$dmc_dry    = 'run' !== $dmc_mode;

if ( version_compare( get_bloginfo( 'version' ), '6.2', '<' ) ) {
	WP_CLI::error( 'WordPress 6.2 or later is needed to scrub safely. Update core first.' );
}

// Guard: a real run only ever touches a staging site.
if ( ! $dmc_dry ) {
	$dmc_host = (string) wp_parse_url( home_url(), PHP_URL_HOST );
	if ( 'staging' !== wp_get_environment_type() && ! str_ends_with( $dmc_host, '.' . $dmc_domain ) ) {
		WP_CLI::error( "Refusing to scrub {$dmc_host}: it is not a staging site." );
	}
}

$dmc_p = $wpdb->prefix;

$dmc_table_exists = static function ( $table ) use ( $wpdb ) {
	return $table === $wpdb->get_var( $wpdb->prepare( 'SHOW TABLES LIKE %s', $wpdb->esc_like( $table ) ) );
};

// Runs a prepared query and stops the whole scrub if it fails, so a partial scrub never reports success.
// Identifiers use %i, values %s or %d.
$dmc_q = static function ( $sql, ...$values ) use ( $wpdb ) {
	$result = $wpdb->query( $wpdb->prepare( $sql, ...$values ) ); // phpcs:ignore WordPress.DB.PreparedSQL.NotPrepared
	if ( false === $result ) {
		WP_CLI::error( 'Scrub stopped, staging may still hold personal data. Query failed: ' . $wpdb->last_error );
	}
	return $result;
};
$dmc_v = static function ( $sql, ...$values ) use ( $wpdb ) {
	return (int) $wpdb->get_var( $wpdb->prepare( $sql, ...$values ) ); // phpcs:ignore WordPress.DB.PreparedSQL.NotPrepared
};

// Administrators, read from the capabilities meta so plugins that filter user queries cannot hide any.
$dmc_admins = array_map(
	'intval',
	$wpdb->get_col(
		$wpdb->prepare(
			'SELECT user_id FROM %i WHERE meta_key = %s AND meta_value LIKE %s',
			$wpdb->usermeta,
			$dmc_p . 'capabilities',
			'%"administrator"%'
		)
	)
);
if ( empty( $dmc_admins ) ) {
	WP_CLI::error( 'No administrators found, so nothing was scrubbed. Check the table prefix.' );
}
$dmc_keep_ph = implode( ',', array_fill( 0, count( $dmc_admins ), '%d' ) );

$dmc_types    = array( 'shop_order', 'shop_order_refund', 'shop_subscription' );
$dmc_types_ph = implode( ',', array_fill( 0, count( $dmc_types ), '%s' ) );

$dmc_billing  = $wpdb->esc_like( 'billing_' ) . '%';
$dmc_shipping = $wpdb->esc_like( 'shipping_' ) . '%';

// Counts.
$dmc_users  = $dmc_v( "SELECT COUNT(*) FROM %i WHERE ID NOT IN ({$dmc_keep_ph})", $wpdb->users, ...$dmc_admins );
$dmc_orders = $dmc_v( "SELECT COUNT(*) FROM %i WHERE post_type IN ({$dmc_types_ph})", $wpdb->posts, ...$dmc_types );
$dmc_hpos   = $dmc_table_exists( $dmc_p . 'wc_orders' );
if ( $dmc_hpos ) {
	$dmc_orders = max( $dmc_orders, $dmc_v( "SELECT COUNT(*) FROM %i WHERE type IN ({$dmc_types_ph})", $dmc_p . 'wc_orders', ...$dmc_types ) );
}

$dmc_entry_tables = array();
foreach ( array( 'gf_entry', 'gf_entry_meta', 'gf_entry_notes', 'gf_draft_submissions', 'rg_lead', 'rg_lead_detail', 'rg_lead_detail_long', 'rg_lead_meta', 'rg_lead_notes', 'rg_incomplete_submissions', 'wpforms_entries', 'wpforms_entry_fields', 'wpforms_entry_meta' ) as $dmc_table ) {
	if ( $dmc_table_exists( $dmc_p . $dmc_table ) ) {
		$dmc_entry_tables[] = $dmc_p . $dmc_table;
	}
}
$dmc_entries = 0;
foreach ( array( 'gf_entry', 'rg_lead', 'wpforms_entries' ) as $dmc_table ) {
	if ( in_array( $dmc_p . $dmc_table, $dmc_entry_tables, true ) ) {
		$dmc_entries += $dmc_v( 'SELECT COUNT(*) FROM %i', $dmc_p . $dmc_table );
	}
}
$dmc_flamingo_types = array( 'flamingo_inbound', 'flamingo_contact' );
$dmc_flamingo       = $dmc_v( 'SELECT COUNT(*) FROM %i WHERE post_type IN (%s,%s)', $wpdb->posts, ...$dmc_flamingo_types );
$dmc_comments       = $dmc_v( "SELECT COUNT(*) FROM %i WHERE comment_type <> 'order_note' AND user_id NOT IN ({$dmc_keep_ph})", $wpdb->comments, ...$dmc_admins );
$dmc_notes          = $dmc_v( "SELECT COUNT(*) FROM %i WHERE comment_type = 'order_note'", $wpdb->comments );

// "counts" prints key, tab, number lines for the shell to draw as a table.
if ( 'counts' === $dmc_mode ) {
	foreach ( array( 'users' => $dmc_users, 'orders' => $dmc_orders, 'comments' => $dmc_comments, 'entries' => $dmc_entries, 'flamingo' => $dmc_flamingo, 'notes' => $dmc_notes, 'admins' => count( $dmc_admins ) ) as $dmc_key => $dmc_count ) {
		WP_CLI::line( $dmc_key . "\t" . $dmc_count );
	}
	return;
}

if ( $dmc_dry ) {
	WP_CLI::log( sprintf( '  Would anonymise %d non-admin users (%d admins kept).', $dmc_users, count( $dmc_admins ) ) );
	WP_CLI::log( sprintf( '  Would anonymise %d WooCommerce orders, refunds and subscriptions.', $dmc_orders ) );
	WP_CLI::log( sprintf( '  Would delete %d form entries and %d Flamingo messages and contacts.', $dmc_entries, $dmc_flamingo ) );
	WP_CLI::log( sprintf( '  Would anonymise %d comments and reviews, and delete %d order notes.', $dmc_comments, $dmc_notes ) );
	return;
}

// Users: new login, email and name; no password, sessions or personal meta.
$dmc_q(
	"UPDATE %i SET user_login = CONCAT('user', ID), user_nicename = CONCAT('user', ID), user_email = CONCAT('user', ID, '@example.invalid'), display_name = CONCAT('User ', ID), user_url = '', user_pass = '', user_activation_key = '' WHERE ID NOT IN ({$dmc_keep_ph})",
	$wpdb->users,
	...$dmc_admins
);
$dmc_q(
	"UPDATE %i SET meta_value = '' WHERE user_id NOT IN ({$dmc_keep_ph}) AND ( meta_key IN ('first_name','last_name','nickname','description') OR meta_key LIKE %s OR meta_key LIKE %s )",
	$wpdb->usermeta,
	...array_merge( $dmc_admins, array( $dmc_billing, $dmc_shipping ) )
);
$dmc_q(
	"UPDATE %i SET meta_value = CONCAT('user', user_id, '@example.invalid') WHERE user_id NOT IN ({$dmc_keep_ph}) AND meta_key = 'billing_email'",
	$wpdb->usermeta,
	...$dmc_admins
);
$dmc_q(
	"DELETE FROM %i WHERE user_id NOT IN ({$dmc_keep_ph}) AND meta_key IN ('session_tokens','_application_passwords')",
	$wpdb->usermeta,
	...$dmc_admins
);

// Orders stored as posts (legacy storage, or the copy kept in sync with HPOS).
$dmc_q(
	"UPDATE %i pm JOIN %i p ON p.ID = pm.post_id
	SET pm.meta_value = CASE
		WHEN pm.meta_key = '_billing_email' THEN CONCAT('order', p.ID, '@example.invalid')
		WHEN pm.meta_key IN ('_billing_first_name','_shipping_first_name') THEN 'Customer'
		WHEN pm.meta_key IN ('_billing_last_name','_shipping_last_name') THEN CAST(p.ID AS CHAR)
		WHEN pm.meta_key IN ('_billing_country','_shipping_country','_billing_state','_shipping_state') THEN pm.meta_value
		ELSE '' END
	WHERE p.post_type IN ({$dmc_types_ph})
	AND ( pm.meta_key LIKE %s OR pm.meta_key LIKE %s OR pm.meta_key IN ('_customer_ip_address','_customer_user_agent') )",
	$wpdb->postmeta,
	$wpdb->posts,
	...array_merge( $dmc_types, array( '\\_' . $dmc_billing, '\\_' . $dmc_shipping ) )
);
$dmc_q( "UPDATE %i SET post_excerpt = '' WHERE post_type IN ({$dmc_types_ph})", $wpdb->posts, ...$dmc_types );

// Orders in the HPOS tables.
if ( $dmc_hpos ) {
	$dmc_q( "UPDATE %i SET billing_email = CONCAT('order', id, '@example.invalid'), ip_address = '', user_agent = '', customer_note = '' WHERE type IN ({$dmc_types_ph})", $dmc_p . 'wc_orders', ...$dmc_types );
	if ( $dmc_table_exists( $dmc_p . 'wc_order_addresses' ) ) {
		$dmc_q( "UPDATE %i SET first_name = 'Customer', last_name = CAST(order_id AS CHAR), company = '', address_1 = '', address_2 = '', city = '', postcode = '', email = IF(email <> '', CONCAT('order', order_id, '@example.invalid'), ''), phone = ''", $dmc_p . 'wc_order_addresses' );
	}
}
if ( $dmc_table_exists( $dmc_p . 'wc_customer_lookup' ) ) {
	$dmc_q( "UPDATE %i SET username = IF(user_id IS NULL, '', CONCAT('user', user_id)), first_name = 'Customer', last_name = CAST(customer_id AS CHAR), email = CONCAT('customer', customer_id, '@example.invalid'), city = '', postcode = ''", $dmc_p . 'wc_customer_lookup' );
}
if ( $dmc_table_exists( $dmc_p . 'woocommerce_sessions' ) ) {
	$dmc_q( 'TRUNCATE TABLE %i', $dmc_p . 'woocommerce_sessions' );
}

// Form entries.
foreach ( $dmc_entry_tables as $dmc_table ) {
	$dmc_q( 'TRUNCATE TABLE %i', $dmc_table );
}
$dmc_q( 'DELETE pm FROM %i pm JOIN %i p ON p.ID = pm.post_id WHERE p.post_type IN (%s,%s)', $wpdb->postmeta, $wpdb->posts, ...$dmc_flamingo_types );
$dmc_q( 'DELETE FROM %i WHERE post_type IN (%s,%s)', $wpdb->posts, ...$dmc_flamingo_types );

// Comments and reviews by anyone but an admin keep their text but lose who wrote them.
$dmc_q(
	"UPDATE %i SET comment_author = 'Visitor', comment_author_email = '', comment_author_url = '', comment_author_IP = '', comment_agent = '' WHERE comment_type <> 'order_note' AND user_id NOT IN ({$dmc_keep_ph})",
	$wpdb->comments,
	...$dmc_admins
);
// Order notes often quote customer names and emails, so they are deleted.
$dmc_q( "DELETE cm FROM %i cm JOIN %i c ON c.comment_ID = cm.comment_id WHERE c.comment_type = 'order_note'", $wpdb->commentmeta, $wpdb->comments );
$dmc_q( "DELETE FROM %i WHERE comment_type = 'order_note'", $wpdb->comments );

wp_cache_flush();
WP_CLI::success( 'Personal data scrubbed.' );
