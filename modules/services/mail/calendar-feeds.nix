# Calendars from ICS feeds, which Stalwart can't subscribe to itself: a job in
# a container of its own copies the feeds every hour into calendars of the feeds
# account (./default.nix), which shares them read-only with the readers.
{ config, lib, ... }:
let
  cfg = config.meta.self.mail;
  account = "feeds@${cfg.baseDomain}";
  readers = [ "lennart@${cfg.baseDomain}" ];

  # By their name in the URL, which vdirsyncer allows only letters, digits and _
  # in. The URLs go through the shell.
  feeds = {
    chaos_darmstadt = {
      displayName = "Chaos Darmstadt";
      url = "https://api.chaos-darmstadt.de/public.ics";
    };
    # The legal holidays in Hesse. The API gives at most 1095 days at once.
    feiertage = {
      displayName = "Feiertage Hessen";
      url = "https://openholidaysapi.org/PublicHolidays?countryIsoCode=DE&subdivisionCode=DE-HE&languageIsoCode=DE&validFrom=$(date -I -d -6months)&validTo=$(date -I -d +2years)";
    };
  };

  calendarUrl = name: "https://mail.${cfg.baseDomain}/dav/cal/${lib.escapeURL account}/${name}/";
  readAces = lib.concatMapStrings (reader: "<ace><principal><href>/dav/pal/${lib.escapeURL reader}/</href></principal><grant><privilege><read/></privilege></grant></ace>") readers;
in
{
  config = lib.mkIf cfg.enable {
    age.secrets.feeds_mail_password = { };

    isocon.calendar-feeds = {
      # The feeds, and Stalwart on this host.
      outgoingTcpPorts = [{ port = 443; local = true; }];
      credentials.password = config.age.secrets.feeds_mail_password.path;
      config = { pkgs, ... }: {
        services.vdirsyncer = {
          enable = true;
          jobs.calendar-feeds = {
            forceDiscover = true;
            timerConfig = {
              OnBootSec = "5min";
              OnUnitActiveSec = "1h";
            };
            # Changes to a feed's calendar get reverted to the feed, which the
            # service below downloads.
            config = {
              pairs = lib.mapAttrs
                (name: _: {
                  a = "${name}_feed";
                  b = "${name}_calendar";
                  collections = null;
                  conflict_resolution = "a wins";
                })
                feeds;
              storages = lib.concatMapAttrs
                (name: _: {
                  "${name}_feed" = {
                    type = "singlefile";
                    path = "/var/lib/vdirsyncer/calendar-feeds/${name}.ics";
                    read_only = true;
                  };
                  "${name}_calendar" = {
                    type = "caldav";
                    url = calendarUrl name;
                    username = account;
                    "password.fetch" = [ "shell" "cat \"$CREDENTIALS_DIRECTORY/password\"" ];
                  };
                })
                feeds;
            };
          };
        };
        # Downloads the feeds, with the header the holidays API needs, creates
        # their calendars, which vdirsyncer would leave unnamed and open to
        # tasks and memos, and shares them.
        systemd.services."vdirsyncer@calendar-feeds" = {
          path = [ pkgs.curl ];
          serviceConfig.LoadCredential = [ "password" ];
          preStart = ''
            auth="user = \"${account}:$(cat "$CREDENTIALS_DIRECTORY/password")\""
          '' + lib.concatStrings (lib.mapAttrsToList
            (name: feed: ''
              curl -fsS -H 'Accept: text/calendar' -o "$STATE_DIRECTORY/${name}.ics" "${feed.url}"
              status=$(curl -sS -K - -o /dev/null -w '%{http_code}' -X MKCALENDAR -H 'Content-Type: application/xml' \
                --data '<mkcalendar xmlns="urn:ietf:params:xml:ns:caldav" xmlns:D="DAV:"><D:set><D:prop><D:displayname>${feed.displayName}</D:displayname><supported-calendar-component-set><comp name="VEVENT"/></supported-calendar-component-set></D:prop></D:set></mkcalendar>' \
                '${calendarUrl name}' <<< "$auth")
              # 405 if it exists.
              if [[ $status != 201 && $status != 405 ]]; then
                echo "Creating the calendar ${name} failed with HTTP $status" >&2
                exit 1
              fi
              curl -fsS -K - -o /dev/null -X ACL -H 'Content-Type: application/xml' \
                --data '<acl xmlns="DAV:">${readAces}</acl>' \
                '${calendarUrl name}' <<< "$auth"
            '')
            feeds);
        };
      };
    };
  };
}
