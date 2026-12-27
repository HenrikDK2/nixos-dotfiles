{ config, lib, pkgs, inputs, ... }:

let
  harnessSrc = inputs.agent-harness;
  harnessDir = "${config.xdg.configHome}/agent-harness";

  agentCli = pkgs.runCommand "agent-harness-cli" { } ''
    mkdir -p $out/bin
    ln -s ${harnessSrc}/bin/agent $out/bin/agent
  '';

  mkClaudeAgent = { name, description, tools, files }:
    let
      refs = lib.concatMapStringsSep " " (f: "`${harnessDir}/docs/agents/${f}`") files;
    in
    ''
      ---
      name: ${name}
      description: ${description}
      tools: ${tools}
      ---
      You are the `${name}`. Read these in full first: ${refs}. Then do the brief.
    '';

  sessionStartJsonHook = builtins.toJSON {
    agent-harness-sync = {
      SessionStart = [
        {
          type = "command";
          command = "agent harness sync --json";
          timeout = 10;
        }
      ];
    };
  };

  opencodeConfig = builtins.replaceStrings
    [ "{file:../docs/agents/" "{file:docs/agents/" ]
    [ "{file:${harnessDir}/docs/agents/" "{file:${harnessDir}/docs/agents/" ]
    (builtins.readFile "${harnessSrc}/.opencode/opencode.jsonc");

  mkGlobalInstructions = providerDoc: ''
    # Global agent rules

    Before reporting ready, read in full via `read` (never `outline`/`find`), except text already in your system prompt; failure -> `BLOCKED <path>`.
    - All: `${harnessDir}/docs/agents/rules/shared.md` and role prompt, plus files it says to read.
    - Initial thread whose brief names no `role:` (`lead`): `${harnessDir}/docs/agents/roles/lead.md`, `${harnessDir}/docs/agents/rules/planning.md`, `${harnessDir}/docs/agents/rules/token-quality.md`, ${providerDoc}, and any repo-local `AGENTS.md`.
    - Use `agent read`, `agent find`, and `agent outline` for bounded lookups.
    - Load global harness rules first; a repository's `AGENTS.md` and `docs/agents/` overlays win only on explicit contradiction.
  '';
in
{
  home.packages = [
    agentCli
    pkgs.ripgrep
  ];

  # Stable human-readable path to the pinned harness checkout.
  xdg.configFile."agent-harness".source = harnessSrc;

  # OpenCode global config, /grill-me command, and skill.
  xdg.configFile."opencode/opencode.jsonc".text = opencodeConfig;
  xdg.configFile."opencode/commands/grill-me.md".source = "${harnessSrc}/.opencode/commands/grill-me.md";
  xdg.configFile."opencode/skills/grill-me".source = "${harnessSrc}/skills/grill-me";

  # Global agent instructions per host (only load that host's provider file).
  home.file.".claude/CLAUDE.md".text = mkGlobalInstructions "`${harnessDir}/docs/agents/providers/anthropic.md`";
  home.file.".codex/AGENTS.md".text = mkGlobalInstructions "`${harnessDir}/docs/agents/providers/openai.md`";
  home.file.".gemini/GEMINI.md".text = mkGlobalInstructions "`${harnessDir}/docs/agents/providers/google.md`";
  home.file.".agents/AGENTS.md".text = mkGlobalInstructions "only your active provider file under `${harnessDir}/docs/agents/providers/`";

  # Gemini / Antigravity and Codex / T3 Code global hooks & skills.
  home.file.".gemini/config/hooks.json".text = sessionStartJsonHook + "\n";
  home.file.".agents/hooks.json".text = sessionStartJsonHook + "\n";
  home.file.".agents/skills/grill-me".source = "${harnessSrc}/skills/grill-me";

  # Claude Code global subagent definitions.
  home.file.".claude/agents/reviewer.md".text = mkClaudeAgent {
    name = "reviewer";
    description = "Harness reviewer that disproves one candidate diff.";
    tools = "Read, Bash, Grep, Glob";
    files = [ "rules/shared.md" "checklists/code.md" "roles/reviewer.md" ];
  };
  home.file.".claude/agents/scout.md".text = mkClaudeAgent {
    name = "scout";
    description = "Harness scout for read-only lookups and research.";
    tools = "Read, Bash, Grep, Glob, WebSearch, WebFetch";
    files = [ "rules/shared.md" "roles/scout.md" ];
  };
  home.file.".claude/agents/runner.md".text = mkClaudeAgent {
    name = "runner";
    description = "Harness runner that runs briefed checks verbatim.";
    tools = "Read, Bash, Grep, Glob";
    files = [ "rules/shared.md" "roles/runner.md" ];
  };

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
              SessionStart = [
                {
                  matcher = "startup|clear|compact";
                  hooks = [
                    {
                      type = "command";
                      command = "agent harness sync";
                      timeout = 10;
                    }
                  ];
                }
              ];
              SubagentStart = [
                {
                  hooks = [
                    {
                      type = "command";
                      command = "agent harness sync --subagent";
                      timeout = 10;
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
