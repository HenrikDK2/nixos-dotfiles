# Sets Steam's default compatibility tool (the "Steam Play" tool for all
# titles) in config/config.vdf, a text KeyValues file:
#
#   InstallConfigStore > Software > Valve > Steam > CompatToolMapping > "0"
#     { "name" "<tool>"  "config" ""  "priority" "75" }
#
# The same keys and values Steam writes when the default is picked in its
# settings. Everything else is copied through unchanged. Missing blocks are
# created. Usage: awk -v tool=NAME -f set-default-proton.awk config.vdf
#
# Steam writes one token per line: a block name alone on its line, then "{"
# and "}" on lines of their own, and leaves as "key"<tabs>"value". Keys are
# case-insensitive (some installs have "valve"), so paths are compared in
# lower case; lines are printed as Steam wrote them.

function indent(n,    s) {
  s = ""
  while (n-- > 0) s = s "\t"
  return s
}

function leaf(d, key, value) {
  print indent(d) "\"" key "\"\t\t\"" value "\""
}

function tool_block(d) {
  leaf(d, "name", tool)
  leaf(d, "config", "")
  leaf(d, "priority", "75")
}

# Lower-case path of the block opened at depth d, e.g.
# "installconfigstore/software".
function path_at(d,    i, p) {
  p = ""
  for (i = 1; i <= d; i++) p = p (i > 1 ? "/" : "") stack[i]
  return p
}

BEGIN {
  if (tool == "") { print "set-default-proton: tool not set" > "/dev/stderr"; exit 2 }
  steam = "installconfigstore/software/valve/steam"
  target = steam "/compattoolmapping/0"
  depth = 0
  pending = ""
  done = 0
}

{
  line = $0
  sub(/^[ \t]+/, "", line)
  sub(/[ \t\r]+$/, "", line)

  if (line ~ /^"[^"]*"$/) {
    # Block name; its "{" follows on the next line.
    pending = substr(line, 2, length(line) - 2)
    print
    next
  }

  if (line == "{") {
    stack[++depth] = tolower(pending)
    pending = ""
    seen[path_at(depth)] = 1
    print
    next
  }

  if (line == "}") {
    p = path_at(depth)
    if (p == target) {
      # Our own values replace whatever the block held.
      tool_block(depth)
      done = 1
    } else if (p == steam "/compattoolmapping" && !seen[target]) {
      print indent(depth) "\"0\""
      print indent(depth) "{"
      tool_block(depth + 1)
      print indent(depth) "}"
      seen[target] = 1
      done = 1
    } else if (p == steam && !seen[p "/compattoolmapping"]) {
      print indent(depth) "\"CompatToolMapping\""
      print indent(depth) "{"
      print indent(depth + 1) "\"0\""
      print indent(depth + 1) "{"
      tool_block(depth + 2)
      print indent(depth + 1) "}"
      print indent(depth) "}"
      seen[p "/compattoolmapping"] = seen[target] = 1
      done = 1
    }
    depth--
    print
    next
  }

  # A leaf inside the target block is dropped: tool_block rewrites the block.
  if (path_at(depth) == target && tolower(line) ~ /^"(name|config|priority)"[ \t]/) next

  print
}

END {
  # Unbalanced braces, or no Software/Valve/Steam block to put it in: fail,
  # so the caller keeps the original file.
  if (depth != 0 || !done) exit 1
}
