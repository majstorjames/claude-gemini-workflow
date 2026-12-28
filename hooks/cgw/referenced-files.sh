#!/usr/bin/env bash
#
# claude-gemini-workflow: files the diff references but does not contain
# ----------------------------------------------------------------------
# Reads a unified diff on stdin. For every ADDED line in a JS/TS file it finds
# relative module specifiers (`from './x'`, `import './x'`, `import('./x')`,
# `require('./x')`, `export ... from '../y/z'`), resolves them against the
# importing file's directory with the usual extensions, and keeps the ones that
# exist in the INDEX (the staged tree, read with `git show :path`, never the
# working tree), are not themselves in the diff, and are not matched by an
# exclude pattern.
#
# Why: the reviewer has no tools. A commit that moves code into an already
# committed file calls into a file the reviewer cannot see; left to itself it
# tries a tool call to read it, and the reply ends in "malformed function call"
# with no verdict. Handing it the referenced file as context fixes that.
#
# Usage:
#   referenced-files.sh [--list] [--max-bytes N] [--max-file-bytes N] [--] [EXCLUDE_GLOB...]
#
#   --list            print only the resolved paths, one per line
#   (default)         print the prompt section: a labelled header, then each file
#                     with a path header, then the files omitted for size by name.
#                     Prints nothing when no file qualifies.
#   --max-bytes       total byte budget for file contents (default 60000)
#   --max-file-bytes  cap for one file (default 30000)
#   EXCLUDE_GLOB      git pathspec globs, the same form as REVIEW_EXCLUDE in the hook
#
# Run from anywhere inside the repo; paths are repo-root relative.
# Bash 3.2 compatible (macOS system bash), safe under `set -u`.
set -euo pipefail

MODE="render"
MAX_BYTES=60000
MAX_FILE_BYTES=30000
while [ $# -gt 0 ]; do
  case "$1" in
    --list) MODE="list"; shift ;;
    --max-bytes) MAX_BYTES="$2"; shift 2 ;;
    --max-file-bytes) MAX_FILE_BYTES="$2"; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
case "$MAX_BYTES$MAX_FILE_BYTES" in
  *[!0-9]*|'') echo "referenced-files: byte limits must be whole numbers" >&2; exit 2 ;;
esac

EXCLUDES=()
for pattern in "$@"; do
  EXCLUDES+=( ":(exclude,glob)$pattern" )
done

cd "$(git rev-parse --show-toplevel)"

# One perl pass over the diff. Prints "D<TAB>path" for every path the diff
# touches (old and new names) and "R<TAB>candidate" for every relative specifier
# on an added line of a JS/TS file, already joined to the importer's directory
# and normalised (no `.` or `..` segments). A specifier that climbs above the
# repo root is dropped.
PARSED="$(perl -ne '
  BEGIN { $cur = ""; $hdr = 0 }
  sub norm {
    my @out;
    for my $seg (split m{/}, $_[0]) {
      next if $seg eq "" || $seg eq ".";
      if ($seg eq "..") { return undef unless @out; pop @out; next }
      push @out, $seg;
    }
    return join("/", @out);
  }
  if (/^diff --git /) { $hdr = 1; $cur = ""; next }
  if (/^@@/) { $hdr = 0; next }
  if ($hdr && /^\+\+\+ (?:b\/)?(.*?)\s*$/) {
    my $p = $1; $cur = ($p eq "/dev/null") ? "" : $p;
    print "D\t$cur\n" if $cur ne "";
    next;
  }
  if ($hdr && /^--- (?:a\/)?(.*?)\s*$/) { print "D\t$1\n" if $1 ne "/dev/null"; next }
  next if $hdr;
  next unless /^\+/;
  next unless $cur =~ /\.(?:[cm]?[jt]sx?|[cm]ts)$/;
  my $dir = $cur; $dir =~ s{/?[^/]*$}{};
  my @specs;
  push @specs, $1 while /\bfrom\s*["\x27](\.\.?\/[^"\x27]+)["\x27]/g;
  push @specs, $1 while /\bimport\s*["\x27](\.\.?\/[^"\x27]+)["\x27]/g;
  push @specs, $1 while /\bimport\s*\(\s*["\x27](\.\.?\/[^"\x27]+)["\x27]/g;
  push @specs, $1 while /\brequire\s*\(\s*["\x27](\.\.?\/[^"\x27]+)["\x27]/g;
  for my $s (@specs) {
    $s =~ s/[?#].*$//;
    my $n = norm(($dir eq "" ? "" : "$dir/") . $s);
    print "R\t$n\n" if defined $n && $n ne "";
  }
')"

IN_DIFF="$(printf '%s\n' "$PARSED" | sed -n 's/^D	//p')"
CANDIDATES="$(printf '%s\n' "$PARSED" | sed -n 's/^R	//p')"

# True when $1 is a file in the index and no exclude pattern matches it.
in_index() {
  local out
  out="$(git ls-files --cached -- ":(literal)$1" ${EXCLUDES[@]+"${EXCLUDES[@]}"} 2>/dev/null || true)"
  [ "$out" = "$1" ]
}

# Resolve one candidate base path to an indexed file, or print nothing.
resolve() {
  local base="$1" try
  local tries=()
  case "$base" in
    *.ts|*.tsx|*.mts|*.cts|*.js|*.jsx|*.mjs|*.cjs|*.json) tries+=( "$base" ) ;;
  esac
  # TS ESM style: `./x.js` names the source file x.ts.
  case "$base" in
    *.js) tries+=( "${base%.js}.ts" "${base%.js}.tsx" ) ;;
    *.mjs) tries+=( "${base%.mjs}.mts" ) ;;
  esac
  tries+=( "$base.ts" "$base.tsx" "$base.js" "$base.jsx" "$base.mjs"
           "$base/index.ts" "$base/index.tsx" "$base/index.js" )
  for try in "${tries[@]}"; do
    if in_index "$try"; then printf '%s\n' "$try"; return 0; fi
  done
  return 0
}

FOUND=""
while IFS= read -r cand; do
  [ -n "$cand" ] || continue
  path="$(resolve "$cand")"
  [ -n "$path" ] || continue
  if printf '%s\n' "$IN_DIFF" | grep -Fxq -- "$path"; then continue; fi
  if [ -n "$FOUND" ] && printf '%s\n' "$FOUND" | grep -Fxq -- "$path"; then continue; fi
  FOUND="${FOUND:+$FOUND
}$path"
done <<EOF
$CANDIDATES
EOF

[ -n "$FOUND" ] || exit 0

if [ "$MODE" = "list" ]; then
  printf '%s\n' "$FOUND"
  exit 0
fi

printf '%s\n' "=== REFERENCED FILES (context only, not part of this change; do not review them, use them only to understand the diff) ==="
printf '%s\n' "These files are referenced by the added lines of the diff but are not changed by it. Each is the staged (index) version."
printf '%s\n' ""
USED=0
OMITTED=""
while IFS= read -r path; do
  size="$(git cat-file -s ":$path")"
  if [ "$size" -gt "$MAX_FILE_BYTES" ] || [ $((USED + size)) -gt "$MAX_BYTES" ]; then
    OMITTED="${OMITTED:+$OMITTED
}$path ($size bytes)"
    continue
  fi
  USED=$((USED + size))
  printf '%s\n' "----- FILE: $path -----"
  git show ":$path"
  # Keep the next header on its own line when the file has no final newline.
  [ "$size" -gt 0 ] && [ -n "$(git show ":$path" | tail -c 1)" ] && printf '\n'
  printf '%s\n' "----- END FILE: $path -----"
  printf '%s\n' ""
done <<EOF
$FOUND
EOF
if [ -n "$OMITTED" ]; then
  printf '%s\n' "Referenced but omitted for size (contents not shown):"
  printf '%s\n' "$OMITTED" | sed 's/^/  - /'
fi
exit 0
