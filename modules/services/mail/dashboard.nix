# The mail server's Grafana dashboard, from the metrics Stalwart sends to the
# monitoring's OTLP receiver (./default.nix).
{ config, lib, ... }:
let
  inherit (import ../monitoring/dashboard.nix { inherit lib; }) query graph dashboard;

  # How much the counters grew in `range`. Each of Stalwart's starts has an
  # instance label of its own and sends a counter only once it's above zero, so
  # a series without a value at the range's start grew by all of its value, which
  # increase() would miss.
  increase = range: counters: lib.concatMapStringsSep " + " (counter:
    let series = ''stalwart_${counter}_total{job="stalwart"}''; in
    "(sum(last_over_time(${series}[${range}]) - (${series} offset ${range} or last_over_time(${series}[${range}]) * 0)) or vector(0))"
  ) counters;
  perHour = increase "1h";
  gauge = metric: ''sum(stalwart_${metric}{job="stalwart"}) or vector(0)'';
  # The mails that ./gmail-send handled with `result` in `range`. Its counters
  # start at zero, so increase() sees all of their growth.
  gmail = result: range: ''round(sum(increase(gmail_send_mails_total{job="gmail-send",result="${result}"}[${range}]))) or vector(0)'';
  p95 = histogram: ''histogram_quantile(0.95, sum by (le) (rate(stalwart_${histogram}_seconds_bucket{job="stalwart"}[$__rate_interval])))'';

  # A number for the chosen time range.
  stat = title: expr: {
    type = "stat";
    inherit title;
    targets = [ (query expr "" // { refId = "A"; instant = true; range = false; }) ];
    fieldConfig.defaults.unit = "short";
    options = { colorMode = "none"; graphMode = "none"; reduceOptions.calcs = [ "lastNotNull" ]; };
    w = 4;
    h = 4;
  };
  wide = panel: panel // { w = 12; h = 8; };
  # The title names the only series.
  single = title: unit: expr: wide (lib.recursiveUpdate (graph title unit [ (query expr title) ]) { options.legend.showLegend = false; });

  panels = [
    (stat "Mail received" (increase "$__range" [ "message_ingest_ham" "message_ingest_spam" ]))
    (stat "Spam" (increase "$__range" [ "message_ingest_spam" ]))
    (stat "Sent to other servers" (increase "$__range" [ "delivery_delivered" ]))
    (stat "Bounced" (increase "$__range" [ "delivery_dsn_perm_fail" ]))
    (stat "Messages in the queue" (gauge "queue_count"))
    (stat "Failed logins" (increase "$__range" [ "auth_failed" ]))
    (wide (graph "Incoming mail per hour" "short" [
      (query (perHour [ "message_ingest_ham" ]) "Not spam")
      (query (perHour [ "message_ingest_spam" ]) "Spam")
    ]))
    (wide (graph "Outgoing mail per hour" "short" [
      (query (perHour [ "delivery_delivered" ]) "Delivered")
      (query (perHour [ "queue_rescheduled" ]) "Retried later")
      (query (perHour [ "delivery_dsn_perm_fail" ]) "Bounced")
    ]))
    (single "Messages in the queue" "short" (gauge "queue_count"))
    (wide (graph "Logins per hour" "short" [
      (query (perHour [ "auth_success" ]) "Successful")
      (query (perHour [ "auth_failed" ]) "Failed")
      (query (perHour [ "security_authentication_ban" "security_abuse_ban" "security_scan_ban" "security_loiter_ban" ]) "Addresses banned")
    ]))
    (wide (graph "Spam filter lookup errors per hour" "short" [
      (query (perHour [ "spam_dnsbl_error" ]) "DNS blocklists")
      (query (perHour [ "spam_pyzor_error" ]) "Pyzor")
    ]))
    (wide (graph "Open connections" "short" [
      (query (gauge "smtp_active_connections") "SMTP in")
      (query (gauge "delivery_active_connections") "SMTP out")
      (query (gauge "imap_active_connections") "IMAP")
      (query (gauge "http_active_connections") "HTTP")
    ]))
    (single "Memory" "bytes" ''sum(stalwart_server_memory_bytes{job="stalwart"})'')
    (wide (graph "Response time, 95th percentile" "s" [
      (query (p95 "smtp_request_time") "SMTP")
      (query (p95 "imap_request_time") "IMAP")
      (query (p95 "http_request_time") "HTTP")
    ]))
    (stat "Sent through Gmail" (gmail "sent" "$__range"))
    # The bridge gets a token every hour, or every minute after a failure. No
    # data means that the bridge sends no metrics.
    (lib.recursiveUpdate
      (stat "Since the last Gmail token" ''time() - max(gmail_send_token_refreshed_seconds{job="gmail-send"})'')
      { fieldConfig.defaults.unit = "s"; })
    (wide (graph "Mail through Gmail per hour" "short" [
      (query (gmail "sent" "1h") "Sent")
      (query (gmail "temporary" "1h") "Retried later")
      (query (gmail "permanent" "1h") "Refused")
    ]))
  ];
in
{
  config = lib.mkIf (config.meta.self.monitoring.enable && config.meta.services.mail.host != null) {
    isocon.monitoring.config = { pkgs, ... }: {
      services.grafana.provision.dashboards.settings.providers = [{
        name = "Mail";
        options.path = pkgs.writeTextDir "mail.json" (builtins.toJSON (dashboard { uid = "mail"; title = "Mail"; inherit panels; }));
      }];
    };
  };
}
