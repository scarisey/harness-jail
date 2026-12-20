{
  copier,
  writeShellApplication,
}:
writeShellApplication {
  name = "template-init";
  runtimeInputs = [copier];
  text = ''
    exec copier copy \
      --vcs-ref main \
      gh:scarisey/harness-jail \
      "$@"
  '';
}
