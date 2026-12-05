# What the sandbox can see, and how runsc runs it. The guest's closure is
# bind-mounted read-only (not copied), the directories it persists are in
# /var/lib/isocon/<name> on the host, and everything else is an in-memory
# overlay that resets on restart.
{ config, lib, pkgs, ... }:
let
  cfg = config.isocon;
  inherit (import ./names.nix { inherit lib; }) unit uidBase runtimeDir holder machineId units;

  # runsc runs as the container's root, in its user namespace (./network.nix,
  # ./hardening.nix).
  runsc = name: "${pkgs.util-linux}/bin/nsenter --user=${holder name}/ns/user -- ${pkgs.gvisor}/bin/runsc --root ${runtimeDir name}/runsc";

  # Always the users' and groups' IDs, which the owners of persisted files
  # depend on, and the journal, which would otherwise fill the memory. Sorted,
  # so that a directory is mounted before the ones inside it.
  persisted = container: lib.sort lib.lessThan (lib.unique ([ "/var/lib/nixos" "/var/log/journal" ] ++ lib.catAttrs "path" container.persist));
  stateDir = name: "/var/lib/isocon/${name}";

  # runsc as the container's host user, from root's units: as root, it would
  # leave root's files in the container's runtime directory.
  runscAsUser = name: "${pkgs.util-linux}/bin/setpriv --reuid=${toString (uidBase name)} --regid=${toString (uidBase name)} --clear-groups -- ${runsc name}";

  # How a backup stops or pauses the container around reading its files, if
  # it runs, and afterwards undoes only that, as noted in the backup job's
  # $RUNTIME_DIRECTORY. runsc pause stops all of the guest's processes once
  # their system calls are done, and gVisor writes through to the persisted
  # directories, so the host then sees them as after a crash.
  backupCommands = name:
    let
      around = prepare: cleanup: {
        backupPrepareCommand = "if systemctl is-active --quiet ${unit name}.service; then ${prepare} && touch \"$RUNTIME_DIRECTORY/isocon-prepared\"; fi";
        backupCleanupCommand = "if [ -e \"$RUNTIME_DIRECTORY/isocon-prepared\" ]; then ${cleanup}; fi";
      };
    in
    {
      stop = around "systemctl stop ${unit name}.service" "systemctl start ${unit name}.service";
      pause = around "${runscAsUser name} pause ${name}" "${runscAsUser name} resume ${name}";
      run = { };
    };

  # Each of the guest's tmpfs and its overlay may fill half of maxMemory, as
  # Linux lets tmpfs fill half of the RAM. gVisor would take the host's RAM.
  sizeOptions = container: lib.optional (container.maxMemory != null) "size=${toString (container.maxMemory * 512)}m";

  # What systemd and its services in the guest need, as each capability opens
  # more of the gVisor kernel to the guest. Notably missing are NET_RAW (no raw
  # sockets) and SYS_BOOT: without it, gVisor's reboot() fails with EPERM, so
  # systemd-shutdown exits the container at the end of a shutdown. With it,
  # reboot() fails with ENOSYS and systemd-shutdown freezes.
  capabilities = container: [
    "AUDIT_WRITE"
    "CHOWN"
    "DAC_OVERRIDE"
    "DAC_READ_SEARCH"
    "FOWNER"
    "FSETID"
    "IPC_LOCK"
    "KILL"
    "MKNOD"
    "NET_BIND_SERVICE"
    # PrivateUsers= in units: mapping root into a user namespace needs it.
    "SETFCAP"
    "SETGID"
    "SETPCAP"
    "SETUID"
    "SYS_ADMIN"
    "SYS_CHROOT"
    "SYS_NICE"
    "SYS_RESOURCE"
  ] ++ container.capabilities;

  bundle = name: container: pkgs.writeTextDir "config.json" (builtins.toJSON {
    ociVersion = "1.0.0";
    process = {
      user = { uid = 0; gid = 0; };
      args = [ "${container.toplevel}/init" ];
      env = [ "PATH=/run/current-system/sw/bin" "container=gvisor" ]
        ++ lib.optional (container.credentials != { }) "CREDENTIALS_DIRECTORY=/run/host/credentials";
      cwd = "/";
      capabilities = lib.genAttrs [ "bounding" "effective" "inheritable" "permitted" ] (_: map (c: "CAP_${c}") (capabilities container));
    };
    root.path = "${runtimeDir name}/rootfs";
    hostname = name;
    mounts = [
      { destination = "/proc"; type = "proc"; source = "proc"; }
      { destination = "/dev"; type = "tmpfs"; source = "tmpfs"; }
      { destination = "/sys"; type = "sysfs"; source = "sysfs"; options = [ "ro" "nosuid" "noexec" "nodev" ]; }
      # Mounted here so that neither stage 2 nor systemd mounts these with
      # options gVisor rejects (tmpfs size=N%, cgroup2 memory_recursiveprot).
      { destination = "/sys/fs/cgroup"; type = "cgroup"; source = "cgroup"; options = [ "nosuid" "noexec" "nodev" ]; }
      { destination = "/run"; type = "tmpfs"; source = "tmpfs"; options = [ "nosuid" "nodev" "mode=755" ] ++ sizeOptions container; }
      { destination = "/dev/shm"; type = "tmpfs"; source = "tmpfs"; options = [ "nosuid" "nodev" "mode=1777" ] ++ sizeOptions container; }
      # Instead of the one gVisor mounts by itself, which has no size option.
      { destination = "/tmp"; type = "tmpfs"; source = "tmpfs"; options = [ "nosuid" "nodev" "mode=1777" ] ++ sizeOptions container; }
      { destination = "/nix/store"; type = "bind"; source = "${runtimeDir name}/store"; options = [ "rbind" "ro" ]; }
    ] ++ map (path: { destination = path; type = "bind"; source = "${stateDir name}${path}"; options = [ "rbind" "rw" ]; }) (persisted container)
    # The credentials the host's systemd loaded for the unit. Like with
    # systemd-nspawn, the guest's systemd takes them over as its system
    # credentials from $CREDENTIALS_DIRECTORY. They belong to the host's root,
    # which the guest sees as nobody, so the directory above keeps nobody out.
    ++ lib.optionals (container.credentials != { }) [
      { destination = "/run/host"; type = "tmpfs"; source = "tmpfs"; options = [ "nosuid" "nodev" "mode=700" ]; }
      { destination = "/run/host/credentials"; type = "bind"; source = "/run/credentials/${unit name}.service"; options = [ "rbind" "ro" ]; }
    ];
    # The container's network namespace, set up by ./network.nix.
    linux.namespaces = map (type: { inherit type; }) [ "pid" "ipc" "uts" "mount" ]
      ++ [{ type = "network"; path = "${holder name}/ns/net"; }];
  });

  # runsc passes one file descriptor per OCI mount and runs out below FD 256 with
  # a whole closure. So the unit binds every store path into one directory, which
  # runsc mounts as /nix/store. Like nixos/modules/security/systemd-confinement.nix.
  storeBinds = name: container: pkgs.runCommand "${unit name}-store-binds"
    { closure = pkgs.closureInfo { rootPaths = [ container.toplevel ]; }; } ''
    dir=$out/lib/systemd/system/${unit name}.service.d
    mkdir -p $dir
    {
      echo '[Service]'
      while read -r path; do
        echo "BindReadOnlyPaths=$path:${runtimeDir name}/store/$(basename "$path")"
      done < $closure/store-paths
    } > $dir/store-binds.conf
  '';
in
{
  options.isocon = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule ({ name, config, ... }: {
      options.backup = lib.mkOption {
        type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
        readOnly = true;
        description = "What the host backs up of the container, as options of services.restic.backups.<name>, or null if nothing: the `paths` on the host (the backupPaths of the persisted directories with backup set, and the guest's /var/lib/nixos with the IDs that own them), and unless duringBackup is run, the `backupPrepareCommand` and `backupCleanupCommand` that stop or pause the container around the backup, which need the job's $RUNTIME_DIRECTORY. A restore needs the container stopped.";
        default =
          let paths = lib.concatMap ({ backup, backupPaths, ... }: lib.optionals backup backupPaths) config.persist;
          in if paths == [ ] then null else {
            paths = map (path: stateDir name + path) ([ "/var/lib/nixos" ] ++ paths);
          } // (backupCommands name).${config.duringBackup};
      };
    }));
  };

  config = lib.mkMerge [
    {
      # pkgs.gvisor, updated. Unconditional, so that pkgs does not depend on cfg.
      nixpkgs.overlays = [ (final: prev: { gvisor = prev.callPackage ./gvisor.nix { inherit (prev) gvisor; }; }) ];
    }

    (lib.mkIf (cfg != { }) {
      assertions = [{
        # Provided by the overlay above, see ./gvisor.nix.
        assertion = lib.versionAtLeast pkgs.gvisor.version "20260921";
        message = "isocon needs gVisor 20260921 or newer, for systemd as PID 1.";
      }];

      # For the debug command at the top of ./default.nix.
      environment.systemPackages = [ pkgs.gvisor ];

      systemd.packages = lib.mapAttrsToList storeBinds cfg;

      # journalctl -m on the host reads every machine's directory in
      # /var/log/journal, so also the guests' persisted journals through these.
      systemd.tmpfiles.rules = lib.mapAttrsToList
        (name: _: "L /var/log/journal/${machineId name} - - - - ${stateDir name}/var/log/journal/${machineId name}")
        cfg;

      systemd.services = units cfg (name: container: {
        serviceConfig = {
          RuntimeDirectory = [ "isocon/${name}" "isocon/${name}/rootfs" ];
          # Owned by the container's root, and closed to host users.
          StateDirectory = "isocon/${name}";
          StateDirectoryMode = "0700";
          StateDirectoryQuota = lib.mkIf (container.maxDisk != null) "${toString container.maxDisk}G";
          LoadCredential = lib.mapAttrsToList (credential: path: "${credential}:${path}") container.credentials;
          # The persisted directories, which runsc needs to exist. Not with
          # StateDirectory=: it would chown them back once a guest service
          # owns one.
          ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p ${lib.concatMapStringsSep " " (path: "${stateDir name}${path}") (persisted container)}";
          # The sandbox gets a cgroup below this unit's (see ./hardening.nix),
          # so systemd still accounts for and stops all of it. --directfs=false
          # leaves all host file access to the gofer, so the sentry runs as the
          # container's nobody without capabilities and gets a narrower seccomp
          # filter.
          ExecStart = "${runsc name} --network=sandbox --overlay2=${lib.concatStringsSep "," ([ "root:memory" ] ++ sizeOptions container)} --in-sandbox-cgroup=v2 --directfs=false run --bundle ${bundle name container} ${name}";
          # First resume the container if a backup paused it, as runsc exec
          # refuses paused ones. SIGRTMIN+3 makes systemd in the guest shut
          # down cleanly. runsc kill only knows the standard signals, so send
          # it from inside the guest. Then wait, as systemd kills what is left
          # as soon as ExecStop= returns. The wait fails if the guest is
          # already gone, which is fine.
          ExecStop = lib.optional (container.backup != null && container.duringBackup == "pause") "-${runsc name} resume ${name}" ++ [
            "${runsc name} exec ${name} /run/current-system/sw/bin/kill -s RTMIN+3 1"
            "-${runsc name} wait ${name}"
          ];
          ExecStopPost = "-${runsc name} delete -force ${name}";
        };
      });
    })
  ];
}
