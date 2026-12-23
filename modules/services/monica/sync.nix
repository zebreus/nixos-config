# Copies my contacts in Stalwart (../mail) into Monica, and Monica's calendars
# of dates and reminders into calendars of its mail account, which shares them
# read-only with me. Monica's changes to contacts stay in Monica until its
# cards are checked against Stalwart's.
{ config, lib, ... }:
let
  cfg = config.meta.self.monica;
  mailDomain = config.meta.services.mail.baseDomain;
  account = lib.escapeURL "monica@${mailDomain}";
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
      config = { pkgs, ... }: {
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
                # Changes in Stalwart get reverted to Monica's.
                dates = {
                  a = "monica_dates";
                  b = "stalwart_dates";
                  collections = null;
                  conflict_resolution = "a wins";
                };
                reminders = {
                  a = "monica_reminders";
                  b = "stalwart_reminders";
                  collections = null;
                  conflict_resolution = "a wins";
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
                };
                monica_dates = monicaLogin // {
                  type = "caldav";
                  url = "${monica}/calendars/${lib.escapeURL user}/${vault}-dates/";
                  read_only = true;
                };
                stalwart_dates = stalwartLogin // {
                  type = "caldav";
                  url = "${stalwart}/cal/${account}/dates/";
                };
                monica_reminders = monicaLogin // {
                  type = "caldav";
                  url = "${monica}/calendars/${lib.escapeURL user}/${vault}-reminders/";
                  read_only = true;
                };
                stalwart_reminders = stalwartLogin // {
                  type = "caldav";
                  url = "${stalwart}/cal/${account}/reminders/";
                };
              };
            };
          };
        };
        # Creates the calendars, which vdirsyncer would leave unnamed and open
        # to every kind of item, and shares them with me.
        systemd.services."vdirsyncer@monica" = {
          path = [ pkgs.curl ];
          serviceConfig.LoadCredential = [ "mail_password" "dav_key" ];
          preStart = ''
            auth="user = \"monica@${mailDomain}:$(cat "$CREDENTIALS_DIRECTORY/mail_password")\""
            # A calendar's name in the URL, its display name, and what it holds.
            calendar() {
              url="${stalwart}/cal/${account}/$1/"
              status=$(curl -sS -K - -o /dev/null -w '%{http_code}' -X MKCALENDAR -H 'Content-Type: application/xml' \
                --data "<mkcalendar xmlns=\"urn:ietf:params:xml:ns:caldav\" xmlns:D=\"DAV:\"><D:set><D:prop><D:displayname>$2</D:displayname><supported-calendar-component-set><comp name=\"$3\"/></supported-calendar-component-set></D:prop></D:set></mkcalendar>" \
                "$url" <<< "$auth")
              # 405 if it exists.
              if [[ $status != 201 && $status != 405 ]]; then
                echo "Creating the calendar $1 failed with HTTP $status" >&2
                exit 1
              fi
              curl -fsS -K - -o /dev/null -X ACL -H 'Content-Type: application/xml' \
                --data '<acl xmlns="DAV:"><ace><principal><href>/dav/pal/${owner}/</href></principal><grant><privilege><read/></privilege></grant></ace></acl>' \
                "$url" <<< "$auth"
            }
            calendar dates "Monica dates" VEVENT
            calendar reminders "Monica reminders" VTODO
          '';
        };
      };
    };
  };
}
