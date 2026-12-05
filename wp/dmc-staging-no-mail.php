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
 * Short-circuits wp_mail(). Postmark's and Post SMTP's own wp_mail() apply this filter too
 * (checked in their code, December 2026). The last priority makes sure nothing later changes the answer.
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
 * Backstop for mailer plugins that send through an HTTP API instead of wp_mail() and PHPMailer.
 */
add_filter(
	'pre_http_request',
	static function ( $response, $args, $url ) {
		$host = (string) wp_parse_url( $url, PHP_URL_HOST );
		$apis = array( 'api.postmarkapp.com', 'api.sendgrid.com', 'api.mailgun.net', 'api.eu.mailgun.net', 'api.brevo.com', 'api.sendinblue.com', 'api.mailjet.com', 'api.sparkpost.com', 'mandrillapp.com', 'api.resend.com', 'api.smtp2go.com', 'api.mailersend.com' );
		if ( in_array( $host, $apis, true ) || preg_match( '/^email(-smtp)?\.[a-z0-9-]+\.amazonaws\.com$/', $host ) ) {
			error_log( 'DMC staging: email API request to ' . $host . ' blocked.' );
			return new WP_Error( 'dmc_staging_no_mail', 'Email is blocked on staging.' );
		}
		return $response;
	},
	PHP_INT_MAX,
	3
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
