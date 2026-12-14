# Helpers for the dashboards written in Nix, like ./looking-glass.nix.
{ lib }:
rec {
  prometheus = { type = "prometheus"; uid = "prometheus"; };
  query = expr: legendFormat: { datasource = prometheus; inherit expr legendFormat; range = true; };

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

  # A read-only dashboard of panels with sizes `w` and `h`, see `place`.
  dashboard = { uid, title, panels }: {
    inherit uid title;
    editable = false;
    schemaVersion = 41;
    time = { from = "now-24h"; to = "now"; };
    refresh = "1m";
    panels = (lib.foldl' place { id = 1; x = 0; y = 0; bottom = 0; panels = [ ]; } panels).panels;
  };
}
