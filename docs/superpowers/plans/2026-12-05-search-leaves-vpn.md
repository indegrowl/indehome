# Searching leaves the VPN — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Prowlarr and FlareSolverr run on the host instead of the `surf` namespace, and the whole laptop resolves names over DNS-over-TLS (Cloudflare, Quad9) instead of Excitel's resolver, so EZTV and RuTracker searches work. qBittorrent stays in `surf`.

**Architecture:** `modules/prowlarr.nix` loses `vpnConfinement`, its port mapping and surf's start hook, and opens 9696 to the LAN with an nftables rule. `modules/arr.nix` points Radarr/Sonarr and Prowlarr's applications at `127.0.0.1`, and drops the namespace→host path (`allowedEgress`, `surf-br` rule). `modules/network.nix` turns on systemd-resolved with strict DoT and stops NetworkManager passing the router's DNS.

**Tech Stack:** NixOS 26.11 flake (`services.resolved`, `networking.networkmanager.dns`), VPN-Confinement, `pkgs.testers.runNixOSTest`, Nix through `scripts/nix.sh`.

**Spec:** `docs/superpowers/specs/2026-12-04-media-stack-design.md`, section "Change: searching leaves the VPN (owner, 2026-12-05)". Read it first.

## Global Constraints

- **DNS:** `services.resolved.enable = true`; DNS-over-TLS strict (`yes`, not `opportunistic`); servers exactly `1.1.1.1#cloudflare-dns.com`, `1.0.0.1#cloudflare-dns.com`, `9.9.9.9#dns.quad9.net`; no fallback servers (empty FallbackDNS). `networking.networkmanager.dns = "systemd-resolved"`. Wi-Fi profile: no `ipv4.dns`, `ipv4.ignore-auto-dns = true`, `ipv6.ignore-auto-dns = true`; method/address unchanged (`manual`, `192.168.1.5/24,192.168.1.1`). Use the option names this nixpkgs actually has (26.11 may use `services.resolved.settings.Resolve.*` rather than `dnsovertls`/`fallbackDns`): check with `nix eval`.
- **Prowlarr:** no `vpnConfinement` on `prowlarr`, `flaresolverr`, `prowlarr-setup`. Port 9696 on the host; firewall `ip saddr 192.168.1.0/24 tcp dport 9696 accept` via `networking.firewall.extraInputRules`; not in `allowedTCPPorts`, `openFirewall = false`, never from `10.77.0.0/24`. `MemoryMax` unchanged (768M / 1G). No `vpnNamespaces.surf.portMappings` entry for 9696; surf's `ExecStartPost` no longer starts prowlarr/flaresolverr.
- **FlareSolverr:** listens on `127.0.0.1:8191` only (`HOST=127.0.0.1` in its environment; confirm FlareSolverr 3.5.2 reads `HOST`). Not opened in the firewall. Proxy field in the declaration stays `http://127.0.0.1:8191/`.
- **prowlarr-setup:** same unit and hardening; it still reaches Prowlarr at `http://127.0.0.1:9696`. Update its comments (no more namespace/kill-switch reasoning).
- **Wiring (modules/arr.nix):** every `http://192.168.15.1:9696` → `http://127.0.0.1:9696`; applications' `baseUrl` → `http://127.0.0.1:7878` / `http://127.0.0.1:8989`. Remove `vpnNamespaces.surf.allowedEgress = [ "192.168.15.5" ]` and the `iifname "surf-br" ip saddr 192.168.15.1 tcp dport { 7878, 8989 } accept` rule. qBittorrent stays at `192.168.15.1:8080`; `allowedIngress 192.168.15.5` stays (declared in modules/qbittorrent.nix; drop the duplicate in prowlarr.nix).
- **Header comments** of prowlarr.nix, arr.nix, surfshark.nix, qbittorrent.nix must describe the new layout (no stale "inside surf" claims for Prowlarr/FlareSolverr).
- **Secrets:** nothing new. No secret value in the repo, store, journal or output. `scripts/check-public.sh` must pass.
- **Do not push.** Commit on the branch only; a push to main is a deploy and the controller does it.

## Review Focus

- The laptop loses all DNS if DoT is refused: the profile must not silently fall back to Excitel either. Check the evaluated resolved.conf has no FallbackDNS and DNSOverTLS=yes.
- Prowlarr's web page must not be reachable from the VPS tunnel (`10.77.0.1`).
- FlareSolverr must not be reachable from the LAN.
- qBittorrent's kill switch must still hold (qbittorrent-vpn VM test).
- Radarr/Sonarr VM test: indexers still sync from Prowlarr with the new addresses.

---

### Task 1: Encrypted DNS

**Files:** Modify `modules/network.nix`, `tests/network-options.sh`.

- [ ] Update `tests/network-options.sh` to expect the constraints above (profile: no `dns`, `ignore-auto-dns` true for ipv4 and ipv6; `networkmanager.dns` = `"systemd-resolved"`; resolved enabled; the evaluated resolved config has `DNSOverTLS=yes`, the three servers, empty `FallbackDNS`). Run it: FAIL.
- [ ] Implement in `modules/network.nix` (comment why: Excitel's DNS blocks tracker sites, spec section named above). Run it: PASS.
- [ ] Commit `feat(network): laptop resolves over DNS-over-TLS, not the ISP's resolver`.

### Task 2: Prowlarr and FlareSolverr on the host

**Files:** Modify `modules/prowlarr.nix`, `modules/arr.nix`, comments in `modules/surfshark.nix` and `modules/qbittorrent.nix`; tests `tests/prowlarr-options.sh`, `tests/arr-options.sh`, `tests/prowlarr.nix`, `tests/arr.nix` (and `tests/surf-fixture.nix` only if needed).

- [ ] Update `tests/prowlarr-options.sh`: the three units have no `vpnConfinement` (`.enable` false or unset); no 9696 port mapping; surf's `ExecStartPost` lacks `prowlarr.service`; `networking.firewall.extraInputRules` has `ip saddr 192.168.1.0/24 tcp dport 9696 accept`; `systemd.services.flaresolverr.environment.HOST` = `"127.0.0.1"`; other checks unchanged. Update `tests/arr-options.sh` for the new URLs and the removed egress/`surf-br` rule. Run both: FAIL.
- [ ] Implement in the modules. Run both: PASS.
- [ ] Update `tests/prowlarr.nix` (VM): services run on the host (not in surf); setup applies the declaration as before; page answers from `lan`, not from `outside`/the tunnel side the fixture models; FlareSolverr answers on `127.0.0.1:8191` on the laptop and not from `lan`. Drop checks that only made sense inside the namespace (Prowlarr's kill switch). Update `tests/arr.nix` for `127.0.0.1` URLs. Run both VM tests and `tests/qbittorrent-vpn.nix`: PASS.
- [ ] Run every `tests/*-options.sh` and `scripts/check-public.sh`: all PASS.
- [ ] Commit `feat(media): Prowlarr and FlareSolverr leave the VPN; qBittorrent stays in it`.
