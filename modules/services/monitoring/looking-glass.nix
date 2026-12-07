# The looking glass at lg.<domain>: a Grafana dashboard of the dn42 router's
# sessions and the mesh, shared publicly. Visitors only choose the time range,
# so nothing they send reaches Prometheus or bird. Shared dashboards have no
# variables, so every machine gets a row of its own.
{ config, lib, ... }:
let
  inherit (config.meta) ipv4Prefix ipv6Prefix;
  domain = "lg.${config.meta.infraDomain}";
  # Grafana shares the dashboard at /public-dashboards/<token>. It takes any
  # UUID as the token, and it's no secret: anyone may look.
  token = "568832b671cc421f840b0bf41dd408f1";

  router = config.meta.services.dn42Router.host;
  peerings = lib.filterAttrs (_: peering: peering.enable) (import ../dn42-router/peerings.nix);
  tunnels = builtins.attrNames (lib.filterAttrs (_: peering: !(peering ? neighbors)) peerings);
  sessions = ''job="dn42", proto="BGP", name!="to_host"'';
  # Series from before the targets had a machine label have none.
  babel = ''job="bird", proto="Babel", machine!=""'';

  # The AS of every session as a query, as bird only knows them by name. An
  # exchange peering has a session per address family (../dn42-router).
  sessionNames = name: peering:
    if peering ? neighbors
    then map (neighbor: "${name}_v${if lib.hasInfix ":" neighbor then "6" else "4"}") peering.neighbors
    else [ name ];
  asNumbers = lib.concatStringsSep " or " (lib.concatLists (lib.mapAttrsToList
    (name: peering: map (session: ''label_replace(vector(${peering.asNumber}), "name", "${session}", "", "")'') (sessionNames name peering))
    peerings));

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
    fieldConfig = {
      defaults = { inherit unit; custom.fillOpacity = 10; };
      overrides = [ ];
    };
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

  # Received above the axis, sent below it.
  traffic = title: selector: lib.recursiveUpdate
    (graph title "bps" [
      (query "rate(node_network_receive_bytes_total{${selector}}[5m]) * 8" "{{device}} in")
      (query "rate(node_network_transmit_bytes_total{${selector}}[5m]) * 8" "{{device}} out")
    ])
    {
      fieldConfig.overrides = [{
        matcher = { id = "byRegexp"; options = ".* out$"; };
        properties = [{ id = "custom.transform"; value = "negative-Y"; }];
      }];
    };

  # A row per value of the label `by`, a column per query. A query's other
  # labels become columns after it, named by its `labels`.
  table = title: by: byTitle: columns:
    let
      refs = lib.imap0 (i: column: column // { refId = lib.elemAt lib.upperChars i; }) columns;
      value = column: "Value #${column.refId}";
    in
    {
      type = "table";
      inherit title;
      targets = map (column: { datasource = prometheus; inherit (column) refId expr; instant = true; format = "table"; }) refs;
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName.Time = true;
            indexByName = lib.listToAttrs (lib.imap0 (i: name: lib.nameValuePair name i)
              ([ by ] ++ lib.concatMap (column: [ (value column) ] ++ builtins.attrNames (column.labels or { })) refs));
            renameByName = lib.mergeAttrsList ([{ ${by} = byTitle; }] ++ map (column: { ${value column} = column.title; } // column.labels or { }) refs);
          };
        }
      ];
      fieldConfig = {
        defaults = { };
        overrides = lib.concatMap
          (column: lib.optional (column ? properties) { matcher = { id = "byName"; options = column.title; }; inherit (column) properties; })
          refs;
      };
      options.sortBy = [{ displayName = byTitle; }];
    };
  stateColumn = expr: {
    title = "State";
    inherit expr;
    properties = [
      { id = "mappings"; value = upMappings; }
      { id = "custom.cellOptions"; value.type = "color-background"; }
    ];
  };
  forColumn = expr: { title = "In state for"; inherit expr; properties = [{ id = "unit"; value = "dtdurations"; }]; };
  routesColumn = title: metric: selector: family: by: {
    inherit title;
    expr = ''sum by (${by}) (${metric}{${selector}, ip_version="${family}"})'';
  };

  machineRow = machine: {
    type = "row";
    title = machine.name;
    panels = [
      (graph "Mesh routes" "short" [ (query ''bird_protocol_prefix_import_count{job="bird", proto="Babel", machine="${machine.name}"}'' "IPv{{ip_version}}") ] // { w = 12; h = 8; })
      (traffic "Mesh traffic" ''machine="${machine.name}", device=~"antibuilding.*"'' // { w = 12; h = 8; })
    ];
  };

  panels = lib.optionals (router != null) [
    (text ''
      # AS4242421403

      The looking glass of the Antibuilding network in dn42, with
      ${ipv4Prefix}.128/27 and ${ipv6Prefix}::/48.

      **dn42 peers:** every BGP session of our router, its state in bird,
      and how many routes the peer sends us (in) and we send it (out).

      **Mesh:** our machines route between each other with babel. A machine
      that loses its links to the others knows fewer routes. The rows at the
      bottom show every machine on its own.

      The traffic graphs show what we receive above the line and what we
      send below it. Choose the time range at the top right to look back.
    '' // { w = 8; h = 10; })
    (table "dn42 peers" "name" "Peer" [
      { title = "AS"; expr = asNumbers; properties = [{ id = "unit"; value = "none"; }]; }
      (stateColumn "max by (name, state) (bird_protocol_up{${sessions}})" // { labels.state = "Info"; })
      (forColumn "max by (name) (bird_protocol_uptime{${sessions}})")
      (routesColumn "IPv4 in" "bird_protocol_prefix_import_count" sessions "4" "name")
      (routesColumn "IPv4 out" "bird_protocol_prefix_export_count" sessions "4" "name")
      (routesColumn "IPv6 in" "bird_protocol_prefix_import_count" sessions "6" "name")
      (routesColumn "IPv6 out" "bird_protocol_prefix_export_count" sessions "6" "name")
    ] // { w = 16; h = 10; })
    (timeline "dn42 sessions" "max by (name) (bird_protocol_up{${sessions}})" "{{name}}" // { w = 24; h = 7; })
    (graph "IPv4 routes from each peer" "short" [ (query ''sum by (name) (bird_protocol_prefix_import_count{${sessions}, ip_version="4"})'' "{{name}}") ] // { w = 12; h = 8; })
    (graph "IPv6 routes from each peer" "short" [ (query ''sum by (name) (bird_protocol_prefix_import_count{${sessions}, ip_version="6"})'' "{{name}}") ] // { w = 12; h = 8; })
    (graph "Route changes from each peer" "cps" [
      (query "sum by (name) (rate(bird_protocol_changes_update_import_receive_count{${sessions}}[5m]) + rate(bird_protocol_changes_withdraw_import_receive_count{${sessions}}[5m]))" "{{name}}")
    ] // { w = 12; h = 8; })
    (traffic "Tunnel traffic with each peer" ''machine="${router}", device=~"${lib.concatStringsSep "|" tunnels}"'' // { w = 12; h = 8; })
  ] ++ [
    (table "Mesh" "machine" "Machine" [
      (stateColumn "max by (machine) (bird_protocol_up{${babel}})")
      (forColumn "max by (machine) (bird_protocol_uptime{${babel}})")
      (routesColumn "IPv4 routes" "bird_protocol_prefix_import_count" babel "4" "machine")
      (routesColumn "IPv6 routes" "bird_protocol_prefix_import_count" babel "6" "machine")
    ] // { w = 12; h = 8; })
    (timeline "Machines reachable" ''up{job="bird", machine!=""}'' "{{machine}}" // { w = 12; h = 8; })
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
