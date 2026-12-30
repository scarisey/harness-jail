{pkgs}:
pkgs.runCommand "harness-jail-docs" {
  nativeBuildInputs = [
    (pkgs.python3.withPackages (ps: [ps.mkdocs ps.mkdocs-material]))
  ];
} ''
  mkdir -p build
  cp -r ${../../../docs} build/docs
  cp ${../../../mkdocs.yml} build/mkdocs.yml
  cd build
  mkdocs build --strict --site-dir "$out"
''
