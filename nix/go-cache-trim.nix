# Go keeps build cache entries for 5 days with no size cap, so the Aspen CI
# runners' caches fill the disk. Go refreshes an entry's mtime when a build
# reads it, so entries in use stay young and survive both passes.
pkgs:
pkgs.writeShellApplication {
  name = "go-cache-trim";
  runtimeInputs = [ pkgs.coreutils pkgs.findutils ];
  text = ''
    limit_kb=$((20 * 1024 * 1024))
    for cache in "$@"; do
      [ -d "$cache" ] || continue
      find "$cache" -type f -mmin +1440 -delete
      size_kb=$(du -sk "$cache" | cut -f1)
      if [ "$size_kb" -gt "$limit_kb" ]; then
        find "$cache" -type f -printf '%T@ %s %p\n' | sort -n |
          while read -r _ bytes path; do
            if [ "$size_kb" -gt "$limit_kb" ]; then
              rm -f "$path"
              size_kb=$((size_kb - bytes / 1024))
            fi
          done
      fi
      du -sh "$cache"
    done
  '';
}
