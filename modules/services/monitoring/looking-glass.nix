# The looking glass at lg.<domain>: a Grafana dashboard of the dn42 router's
# sessions and every machine's bird, shared publicly. Visitors only choose the
# time range, so nothing they send reaches Prometheus or bird. Shared
# dashboards have no variables, so every machine gets a row of its own.
{ config, lib, ... }:
let
  inherit (config.meta) ipv4Prefix ipv6Prefix;
  domain = "lg.${config.meta.domain}";
  # Grafana shares the dashboard at /public-dashboards/<token>. It takes any
  # UUID as the token, and it's no secret: anyone may look.
  token = "568832b671cc421f840b0bf41dd408f1";

  router = config.meta.services.dn42.host;
  peerings = lib.filterAttrs (_: peering: peering.enable) (import ../dn42/peerings.nix);
  tunnels = builtins.attrNames (lib.filterAttrs (_: peering: !(peering ? neighbors)) peerings);
  sessions = ''job="dn42", proto="BGP", name!="to_host"'';

  prometheus = { type = "prometheus"; uid = "prometheus"; };
  query = expr: legendFormat: { datasource = prometheus; inherit expr legendFormat; range = true; };
  upMappings = [{
    type = "value";
    options = {
      "0" = { text = "down"; color = "red"; index = 0; };
      "1" = { text = "up"; color = "green"; index = 1; };
    };
  }];

  text = content: { type = "text"; options = { mode = "markdown"; inherit content; }; };

  graph = title: unit: targets: {
    type = "timeseries";
    inherit title;
    targets = lib.imap0 (i: target: target // { refId = lib.elemAt lib.upperChars i; }) targets;
    fieldConfig.defaults = { inherit unit; custom.fillOpacity = 10; };
    options = {
      legend = { showLegend = true; displayMode = "list"; placement = "bottom"; };
      tooltip.mode = "multi";
    };
  };

  timeline = title: expr: legend: {
    type = "state-timeline";
    inherit title;
    targets = [ (query expr legend // { refId = "A"; }) ];
    fieldConfig.defaults.mappings = upMappings;
    options = { showValue = "never"; mergeValues = true; legend.showLegend = false; };
  };

  traffic = title: selector: graph title "bps" [
    (query "rate(node_network_receive_bytes_total{${selector}}[$__rate_interval]) * 8" "{{device}} in")
    (query "rate(node_network_transmit_bytes_total{${selector}}[$__rate_interval]) * 8" "{{device}} out")
  ];

  # bird's protocols as `show protocols` lists them, with their routes: one row
  # per protocol and address family.
  protocols = title: selector: {
    type = "table";
    inherit title;
    targets = lib.mapAttrsToList
      (refId: metric: { datasource = prometheus; inherit refId; expr = "${metric}{${selector}}"; instant = true; format = "table"; })
      {
        up = "bird_protocol_up";
        uptime = "bird_protocol_uptime";
        imported = "bird_protocol_prefix_import_count";
        exported = "bird_protocol_prefix_export_count";
        filtered = "bird_protocol_prefix_filter_count";
      };
    transformations = [
      { id = "merge"; options = { }; }
      {
        id = "organize";
        options = {
          excludeByName = lib.genAttrs [ "Time" "__name__" "instance" "job" "import_filter" "export_filter" ] (_: true);
          indexByName = lib.listToAttrs (lib.imap0 (i: name: lib.nameValuePair name i)
            [ "machine" "name" "proto" "ip_version" "Value #up" "state" "Value #uptime" "Value #imported" "Value #exported" "Value #filtered" ]);
          renameByName = {
            machine = "Machine";
            name = "Protocol";
            proto = "Type";
            ip_version = "IP";
            "Value #up" = "State";
            state = "Info";
            "Value #uptime" = "Since";
            "Value #imported" = "Imported";
            "Value #exported" = "Exported";
            "Value #filtered" = "Filtered";
          };
        };
      }
    ];
    fieldConfig = {
      defaults = { };
      overrides = [
        {
          matcher = { id = "byName"; options = "State"; };
          properties = [
            { id = "mappings"; value = upMappings; }
            { id = "custom.cellOptions"; value.type = "color-background"; }
          ];
        }
        {
          matcher = { id = "byName"; options = "Since"; };
          properties = [{ id = "unit"; value = "dtdurations"; }];
        }
      ];
    };
    options.sortBy = [{ displayName = "Protocol"; desc = false; }];
  };

  machineRow = machine: {
    type = "row";
    title = machine.name;
    panels = [
      (protocols "Protocols" ''job="bird", machine="${machine.name}", proto=~"Babel|BGP|Static"'' // { w = 24; h = 8; })
      (graph "Routes imported" "short" [ (query ''bird_protocol_prefix_import_count{job="bird", machine="${machine.name}"}'' "{{name}} IPv{{ip_version}}") ] // { w = 12; h = 8; })
      (traffic "Mesh traffic" ''machine="${machine.name}", device=~"antibuilding.*"'' // { w = 12; h = 8; })
    ];
  };

  panels = lib.optionals (router != null) [
    (text ''
      # AS4242421403

      The looking glass of the Antibuilding network in dn42, with
      ${ipv4Prefix}.128/27 and ${ipv6Prefix}::/48. It shows our BGP
      sessions and the routes they carry, and below that the routing of our
      mesh on every machine.

      | Session | AS |
      |---|---|
      ${lib.concatStrings (lib.mapAttrsToList (name: peering: "| ${name} | ${peering.asNumber} |\n") peerings)}
    '' // { w = 8; h = 10; })
    (protocols "dn42 sessions" sessions // { w = 16; h = 10; })
    (timeline "dn42 sessions" "max by (name) (bird_protocol_up{${sessions}})" "{{name}}" // { w = 24; h = 8; })
    (graph "Routes imported" "short" [ (query "bird_protocol_prefix_import_count{${sessions}}" "{{name}} IPv{{ip_version}}") ] // { w = 12; h = 8; })
    (graph "Routes exported" "short" [ (query "bird_protocol_prefix_export_count{${sessions}}" "{{name}} IPv{{ip_version}}") ] // { w = 12; h = 8; })
    (graph "Route updates received" "cps" [
      (query "sum by (name) (rate(bird_protocol_changes_update_import_receive_count{${sessions}}[$__rate_interval]))" "{{name}} updates")
      (query "sum by (name) (rate(bird_protocol_changes_withdraw_import_receive_count{${sessions}}[$__rate_interval]))" "{{name}} withdrawals")
    ] // { w = 12; h = 8; })
    (traffic "Tunnel traffic" ''machine="${router}", device=~"${lib.concatStringsSep "|" tunnels}"'' // { w = 12; h = 8; })
  ] ++ [
    (protocols "The mesh's bird on every machine" ''job="bird", proto=~"Babel|BGP|Static"'' // { w = 24; h = 12; })
    (timeline "Machines" ''up{job="bird"}'' "{{machine}}" // { w = 24; h = 6; })
  ] ++ map machineRow config.meta.managedMachines;

  # Places the panels left to right on Grafana's 24 columns, wrapping where one
  # doesn't fit, and numbers them: shared dashboards fetch a panel's data by
  # its id. A row starts on a new line and holds its panels, collapsed.
  place = state: panel:
    if panel.type == "row" then
      let
        y = state.bottom;
        inner = lib.foldl' place { id = state.id + 1; x = 0; y = y + 1; bottom = y + 1; panels = [ ]; } panel.panels;
      in
      {
        inherit (inner) id;
        x = 0;
        y = y + 1;
        bottom = y + 1;
        panels = state.panels ++ [ (panel // { id = state.id; collapsed = true; gridPos = { x = 0; inherit y; w = 24; h = 1; }; inherit (inner) panels; }) ];
      }
    else
      let
        wraps = state.x + panel.w > 24;
        x = if wraps then 0 else state.x;
        y = if wraps then state.bottom else state.y;
      in
      {
        id = state.id + 1;
        x = x + panel.w;
        inherit y;
        bottom = lib.max state.bottom (y + panel.h);
        panels = state.panels ++ [ (removeAttrs panel [ "w" "h" ] // { id = state.id; gridPos = { inherit x y; inherit (panel) w h; }; }) ];
      };

  dashboard = {
    uid = "looking-glass";
    title = "Looking glass";
    editable = false;
    schemaVersion = 41;
    time = { from = "now-24h"; to = "now"; };
    refresh = "1m";
    panels = (lib.foldl' place { id = 1; x = 0; y = 0; bottom = 0; panels = [ ]; } panels).panels;
  };
in
{
  config = lib.mkIf config.meta.self.monitoring.enable {
    isocon.monitoring.config = { config, pkgs, ... }: {
      services.grafana.provision.dashboards.settings.providers = [{
        name = "Looking glass";
        options.path = pkgs.writeTextDir "looking-glass.json" (builtins.toJSON dashboard);
      }];

      # Shares the dashboard once Grafana has provisioned it.
      systemd.services.grafana-share-looking-glass = {
        after = [ "grafana.service" ];
        wants = [ "grafana.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [ pkgs.curl ];
        serviceConfig = {
          Type = "oneshot";
          LoadCredential = "admin_password";
          TimeoutStartSec = "5min";
        };
        script = ''
          api=http://localhost:${toString config.services.grafana.settings.server.http_port}/api/dashboards/uid/${dashboard.uid}/public-dashboards
          auth="${config.services.grafana.settings.security.admin_user}:$(< "$CREDENTIALS_DIRECTORY/admin_password")"
          until curl -sfu "$auth" "$api" | grep -q ${token} ||
            curl -sfu "$auth" -H 'Content-Type: application/json' -d '${builtins.toJSON { accessToken = token; isEnabled = true; timeSelectionEnabled = true; share = "public"; }}' "$api" > /dev/null; do
            sleep 2
          done
        '';
      };
    };

    services.nginx.virtualHosts.${domain} = {
      enableACME = true;
      forceSSL = true;
      locations."= /".return = "302 /public-dashboards/${token}";
      locations."/".proxyPass = "http://[::1]:2342";
    };
  };
}
