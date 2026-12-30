{ config, lib, pkgs, inputs, ... }:

let
  harnessSrc = inputs.agent-harness;

  agentCli = pkgs.runCommand "agent-harness-cli" { } ''
    mkdir -p $out/bin
    ln -s ${harnessSrc}/bin/agent $out/bin/agent
  '';
in
{
  home.packages = [
    agentCli
    pkgs.ripgrep
  ];

  # Stable human-readable path to the pinned harness checkout.
  xdg.configFile."agent-harness".source = harnessSrc;

  # Skills (OpenCode & generic ~/.agents).
  xdg.configFile."opencode/skills/docs-trim".source = "${harnessSrc}/skills/docs-trim";
  home.file.".agents/skills/docs-trim".source = "${harnessSrc}/skills/docs-trim";
  xdg.configFile."opencode/skills/goal-prompt".source = "${harnessSrc}/skills/goal-prompt";
  home.file.".agents/skills/goal-prompt".source = "${harnessSrc}/skills/goal-prompt";
  xdg.configFile."opencode/skills/grill-me".source = "${harnessSrc}/skills/grill-me";
  home.file.".agents/skills/grill-me".source = "${harnessSrc}/skills/grill-me";
  xdg.configFile."opencode/skills/optimize".source = "${harnessSrc}/skills/optimize";
  home.file.".agents/skills/optimize".source = "${harnessSrc}/skills/optimize";

  # Global agent instructions per host.
  home.file.".claude/CLAUDE.md".source = "${harnessSrc}/AGENTS.md";
  home.file.".codex/AGENTS.md".source = "${harnessSrc}/AGENTS.md";
  home.file.".gemini/GEMINI.md".source = "${harnessSrc}/AGENTS.md";
  home.file.".agents/AGENTS.md".source = "${harnessSrc}/AGENTS.md";

  # Merge harness defaults & hooks into ~/.claude/settings.json without clobbering
  # Claude Code's own dynamic settings (e.g. model, effortLevel).
  home.activation.claudeSettings =
    let
      path = "${config.home.homeDirectory}/.claude/settings.json";
    in
    lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      mkdir -p ${lib.escapeShellArg "${config.home.homeDirectory}/.claude"}
      if [ -s ${lib.escapeShellArg path} ] && ! ${lib.getExe pkgs.jq} -e . ${lib.escapeShellArg path} >/dev/null 2>&1; then
        warnEcho "Claude settings.json does not parse; Nix settings not merged this time."
      else
        ${lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs path;
          format = "json";
          empty = "{}";
          jqOperation = "$dynamic * $static";
          staticSettings = (pkgs.formats.json { }).generate "claude-user-settings" {
            skillListingMaxDescChars = 120;
            disableClaudeAiConnectors = true;
            enableArtifact = false;
            enableWorkflows = false;
            autoCompactWindow = 300000;
            modelSettings."claude-haiku-5-5".autoCompactWindow = 90000;
            env.CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH = "2";
            permissions.deny = [
              "mcp__claude-artifacts"
              "mcp__plugin_claude-platform_docs"
              "mcp__easel"
              "NotebookEdit"
              "WrapUp"
              "mcp__claude-code-remote__create_trigger"
              "mcp__claude-code-remote__update_trigger"
              "mcp__claude-code-remote__delete_trigger"
              "mcp__claude-code-remote__fire_trigger"
              "mcp__claude-code-remote__get_trigger"
              "mcp__claude-code-remote__list_triggers"
              "mcp__claude-code-remote__list_computer_folders"
              "mcp__claude-code-remote__request_computer_folder"
            ];
            hooks = {
              PreToolUse = [
                {
                  matcher = "Bash";
                  hooks = [
                    {
                      type = "command";
                      command = "agent harness guard";
                      timeout = 5;
                    }
                  ];
                }
              ];
            };
          };
        }}
      fi
    '';
}
