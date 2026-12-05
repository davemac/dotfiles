<?php
/**
 * Plugin Name: DMC Staging No Mail
 * Description: Stops all email on staging sites. Installed by stageup and pushstage from ~/dotfiles/wp.
 *
 * Staging holds a copy of the live database, so without this a password reset, a resent order
 * or a scheduled job could email a real customer. It only acts when the site is a staging site.
 *
 * @package DMC
 */

defined( 'ABSPATH' ) || exit;

$dmc_staging_host = (string) wp_parse_url( home_url(), PHP_URL_HOST );

if ( 'staging' !== wp_get_environment_type() && ! str_ends_with( $dmc_staging_host, '.dmctest.com.au' ) ) {
	return;
}

/*
 * Short-circuits wp_mail(). Plugins that replace wp_mail() with their own (Postmark, Post SMTP)
 * apply this filter too. The last priority makes sure nothing later changes the answer.
 */
add_filter(
	'pre_wp_mail',
	static function ( $result, $atts ) {
		error_log( 'DMC staging: email blocked, subject "' . ( $atts['subject'] ?? '' ) . '".' );
		return false;
	},
	PHP_INT_MAX,
	2
);

/*
 * Backstop for anything that reaches PHPMailer without going through the filter above:
 * with no recipients PHPMailer refuses to send.
 */
add_action(
	'phpmailer_init',
	static function ( $phpmailer ) {
		$phpmailer->clearAllRecipients();
	},
	PHP_INT_MAX
);
