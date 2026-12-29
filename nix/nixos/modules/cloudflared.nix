{ config, pkgs, ... }:

let
  tunnelId = "a799dbbd-a209-44f5-a997-e4b90226ece9";
in
{
  environment.systemPackages = [ pkgs.cloudflared ];

  services.cloudflared = {
    enable = true;
    tunnels.${tunnelId} = {
      credentialsFile = "/etc/cloudflared/${tunnelId}.json";
      default = "http_status:404";
      ingress = {
        "mikaelweiss.dev" = "http://localhost:4000";
        "weisssolutions.org" = "http://localhost:4001";
        "pmgforrms.org" = "http://localhost:4003";
        "rachelweiss.org" = "http://localhost:4004";
        "www.rachelweiss.org" = "http://localhost:4004";
        "lunchninja.org" = "http://localhost:4005";
        "vault.mikaelweiss.dev" = "http://localhost:4006";
        "rubrixai.app" = "http://localhost:4007";
        "rubrixai.org" = "http://localhost:4007";
        "deploy.mikaelweiss.dev" = "http://localhost:9000";
        "mikaelmc.com" = "http://localhost:4008";
        "mikaelmc.net" = "http://localhost:4008";
        "parlance.weisssolutions.org" = "http://localhost:4010";
        "orbit.weisssolutions.org" = "http://localhost:4011";
        "sitecompare.weisssolutions.org" = "http://localhost:4013";
        "tally.weisssolutions.org" = "http://localhost:4017";
        "bcresources.weisssolutions.org" = "http://localhost:4018";
        "askpip.ai" = "http://localhost:4019";
        "chronk.app" = "http://localhost:4020";
        "standardworkscorpus.org" = "http://localhost:4012";
        "api.standardworkscorpus.org" = "http://localhost:4012";
        "figcraft-relay.aspengrove.app" = "http://localhost:4014";
        "figcraft-kits.aspengrove.app" = "http://localhost:4016";
        "status.weissfamily.us" = "http://localhost:8470";
      };
    };
  };
}
