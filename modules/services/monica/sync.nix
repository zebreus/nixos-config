# Copies my contacts in Stalwart (../mail) into Monica, and Monica's dates and
# reminders into my calendar. Monica's changes to contacts stay in Monica until
# its cards are checked against Stalwart's.
{ config, lib, ... }:
let
  cfg = config.meta.self.monica;
  mailDomain = config.meta.services.mail.baseDomain;
  owner = lib.escapeURL "lennart@${mailDomain}";
  # My login at Monica, and its vault.
  user = "zebreus@${mailDomain}";
  vault = "01a2a451-c05e-7683-ab5d-6a6a0a5169e0";

  monica = "https://${cfg.subDomain}.${cfg.baseDomain}/dav";
  stalwart = "https://mail.${mailDomain}/dav";
  monicaLogin = {
    username = user;
    "password.fetch" = [ "shell" "cat \"$CREDENTIALS_DIRECTORY/dav_key\"" ];
  };
  stalwartLogin = {
    username = "monica@${mailDomain}";
    "password.fetch" = [ "shell" "cat \"$CREDENTIALS_DIRECTORY/mail_password\"" ];
  };
in
{
  config = lib.mkIf cfg.enable {
    age.secrets.monica_dav_key = { };

    isocon.monica = {
      # Stalwart and Monica, through the host's nginx.
      outgoingTcpPorts = [{ port = 443; local = true; global = false; }];
      # vdirsyncer's status: DynamicUser= keeps it in /var/lib/private/vdirsyncer.
      # Without it, every card would be a conflict.
      persist = [{ path = "/var/lib/private"; backup = true; }];
      credentials.dav_key = config.age.secrets.monica_dav_key.path;
      config = {
        services.monica_6.flags = {
          carddav = true;
          # Without it, Monica drops the contacts' photos.
          file-upload = true;
        };
        services.vdirsyncer = {
          enable = true;
          jobs.monica = {
            forceDiscover = true;
            timerConfig = {
              OnBootSec = "5min";
              OnUnitActiveSec = "5min";
            };
            config = {
              pairs = {
                contacts = {
                  a = "stalwart_contacts";
                  b = "monica_contacts";
                  collections = null;
                  conflict_resolution = "a wins";
                  # Monica's changes stay in Monica, for now.
                  partial_sync = "ignore";
                };
                # Monica's calendars are read-only, so vdirsyncer would revert
                # what it can't copy into them, which deletes my own events.
                # Ignoring that keeps them.
                dates_to_calendar = {
                  a = "monica_dates";
                  b = "stalwart_calendar";
                  collections = null;
                  conflict_resolution = "a wins";
                  partial_sync = "ignore";
                };
                reminders_to_calendar = {
                  a = "monica_reminders";
                  b = "stalwart_calendar";
                  collections = null;
                  conflict_resolution = "a wins";
                  partial_sync = "ignore";
                };
              };
              storages = {
                stalwart_contacts = stalwartLogin // {
                  type = "carddav";
                  url = "${stalwart}/card/${owner}/default/";
                  read_only = true;
                };
                monica_contacts = monicaLogin // {
                  type = "carddav";
                  url = "${monica}/addressbooks/${lib.escapeURL user}/${vault}/";
                  # Monica serves vCard 3.0 unless asked, my cards are 4.0.
                  use_vcard_4 = true;
                };
                monica_dates = monicaLogin // {
                  type = "caldav";
                  url = "${monica}/calendars/${lib.escapeURL user}/${vault}-dates/";
                  read_only = true;
                };
                monica_reminders = monicaLogin // {
                  type = "caldav";
                  url = "${monica}/calendars/${lib.escapeURL user}/${vault}-reminders/";
                  read_only = true;
                };
                stalwart_calendar = stalwartLogin // {
                  type = "caldav";
                  url = "${stalwart}/cal/${owner}/default/";
                };
              };
            };
          };
        };
        # For the logins' password.fetch.
        systemd.services."vdirsyncer@monica".serviceConfig.LoadCredential = [ "mail_password" "dav_key" ];
      };
    };
  };
}
