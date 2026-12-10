# Every module under dir: its .nix files, plus the default.nix of each subfolder
# (which imports whatever else that folder needs). files/ and dot folders hold data.
lib: dir:
lib.concatLists (lib.mapAttrsToList
  (name: type:
    let path = dir + "/${name}"; in
    if type == "directory" then
      if name == "files" || lib.hasPrefix "." name then [ ]
      else if builtins.pathExists (path + "/default.nix") then [ path ]
      else import ./import-all.nix lib path
    else if type == "regular" && lib.hasSuffix ".nix" name && name != "default.nix" then [ path ]
    else [ ])
  (builtins.readDir dir))
