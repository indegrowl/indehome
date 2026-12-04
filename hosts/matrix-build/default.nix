# The build VM for the Matrix import, run on the desktop (flake output nixosConfigurations.matrix-build;
# its .config.system.build.vm is the runner). The desktop shares the private work folder at /work
# and the two chat sources read-only under /src, at the same paths it mounts them in the container.
{ modulesPath, ... }:
{
  imports = [
    "${modulesPath}/virtualisation/qemu-vm.nix"
    ../../modules/matrix-build.nix
  ];

  networking.hostName = "matrix-build";
  indehome.matrixBuild.sourceDirs = {
    "/src/telegram" = "/src/telegram";
    "/src/whatsapp" = "/src/whatsapp";
  };
  system.stateVersion = "26.11";
}
