# Checks dictation and Read Aloud, from native libraries to runtime behavior.
{
  fetchurl,
  lib,
  nodejs_26,
  packages,
  pinOf,
  pkgs,
  presentRows,
  runCommand,
  stdenv,
}:
let
  # Dictation: t3code's server runs transcribe-cpp (libtranscribe.so with
  # ggml's CPU and Vulkan backends) in a worker, with models it downloads
  # from Hugging Face at run time. Nothing is packaged for it; these checks
  # make sure a release keeps working.
  speechScript = runCommand "speech-check-script" { } ''
    mkdir $out
    cp ${../../scripts/speech-check.ts} $out/speech-check.ts
  '';
  # [package, pin name, where its node_modules are, the file the catalog is
  # compiled into]
  speechApps = presentRows [
    [
      packages.t3-unwrapped
      "t3"
      "libexec/t3/node_modules"
      "libexec/t3/t3"
    ]
    [
      (packages.t3-unwrapped-nightly or null)
      "t3-nightly"
      "libexec/t3/node_modules"
      "libexec/t3/t3"
    ]
    [
      packages.t3code-unwrapped
      "t3code"
      "libexec/t3code/resources/app.asar.unpacked/node_modules"
      "libexec/t3code/resources/app.asar"
    ]
    [
      (packages.t3code-unwrapped-nightly or null)
      "t3code-nightly"
      "libexec/t3code-nightly/resources/app.asar.unpacked/node_modules"
      "libexec/t3code-nightly/resources/app.asar"
    ]
  ];
  speechPin = name: (pinOf name).speech;

  # Every library transcribe-cpp ships resolves, in the CLI and the desktop
  # app (whose worker is Electron's executable, so this is its evidence).
  speech-libs = runCommand "speech-libs" { } (
    lib.concatMapStrings (
      a:
      let
        dir = "${builtins.elemAt a 0}/${builtins.elemAt a 2}/@transcribe-cpp";
      in
      ''
        [ -n "$(find ${dir} -name libtranscribe.so)" ] || { echo "${dir}: no libtranscribe.so"; exit 1; }
        n=0
        while read -r f; do
          n=$((n + 1))
          deps=$(${lib.getBin stdenv.cc.libc}/bin/ldd "$f" 2>&1) || { echo "$f: $deps"; exit 1; }
          if grep -q "not found" <<< "$deps"; then echo "$f:"; grep "not found" <<< "$deps"; exit 1; fi
        done < <(find ${dir} -name '*.so*' -type f)
        echo "${dir}: $n libraries resolve"
      ''
    ) speechApps
    + "touch $out"
  );

  # The release's catalog still lists the model speech-smoke uses: its file
  # name and SHA-256, compiled into the CLI and app.asar. A model kept from
  # an earlier catalog (fromCatalog false) isn't the release's to check.
  speech-model-pin = runCommand "speech-model-pin" { } (
    lib.concatMapStrings (
      a:
      let
        s = speechPin (builtins.elemAt a 1);
        file = "${builtins.elemAt a 0}/${builtins.elemAt a 3}";
      in
      lib.optionalString s.fromCatalog ''
        grep -qaF '${s.filename}' ${file} || { echo "${file} doesn't list ${s.filename}"; exit 1; }
        grep -qaF '${s.sha256}' ${file} || { echo "${file} doesn't list the model ${s.sha256}"; exit 1; }
      ''
    ) speechApps
    + "touch $out"
  );

  # Read Aloud downloads a native TTS plugin at run time and loads it through
  # Koffi (dlopen). koffi.node links libvulkan.so.1 so autoPatchelf puts
  # nixpkgs' vulkan-loader on its RUNPATH and the plugin finds Vulkan on NixOS
  # without LD_LIBRARY_PATH.
  koffi-vulkan =
    let
      loader = "${lib.getLib pkgs.vulkan-loader}/lib/libvulkan.so.1";
      inherit (stdenv.hostPlatform.node) arch;
      stub =
        pkgs.runCommandCC "koffi-vulkan-stub.so"
          {
            buildInputs = [ pkgs.vulkan-loader ];
            nativeBuildInputs = [ pkgs.patchelf ];
          }
          ''
            cat <<'EOF' > stub.c
            extern unsigned int vkEnumerateInstanceVersion(unsigned int *);
            void *koffi_vulkan_probe(void) { return (void *)vkEnumerateInstanceVersion; }
            EOF
            $CC -shared -fPIC stub.c -Wl,--no-as-needed -lvulkan -o $out
            patchelf --remove-rpath $out
            patchelf --print-needed $out | grep -qxF 'libvulkan.so.1' \
              || { echo "stub does not need libvulkan.so.1"; exit 1; }
            [ -z "$(patchelf --print-rpath $out)" ] \
              || { echo "stub still has RPATH: $(patchelf --print-rpath $out)"; exit 1; }
          '';
      probe = pkgs.writeText "koffi-vulkan-probe.mjs" ''
        const [koffiPath, stubPath, mode] = process.argv.slice(2);
        const m = { exports: {} };
        process.dlopen(m, koffiPath);
        let err = null;
        try {
          m.exports.load(stubPath);
        } catch (e) {
          err = e;
        }
        if (mode === "expect-load") {
          if (err) {
            console.error("expected koffi.load to succeed:", err);
            process.exit(1);
          }
        } else if (mode === "expect-fail") {
          if (!err) {
            console.error("control failed: koffi.load succeeded without DT_NEEDED libvulkan.so.1");
            process.exit(1);
          }
          if (!/libvulkan\.so\.1/.test(String(err))) {
            console.error("control failed with unexpected error:", err);
            process.exit(1);
          }
        } else {
          console.error("unknown mode:", mode);
          process.exit(1);
        }
      '';
    in
    runCommand "koffi-vulkan"
      {
        nativeBuildInputs = [
          nodejs_26
          pkgs.patchelf
        ];
      }
      (
        lib.concatMapStrings (
          a:
          let
            koffi = "${builtins.elemAt a 0}/${builtins.elemAt a 2}/@koromix/koffi-linux-${arch}/linux_${arch}/koffi.node";
          in
          ''
            [ -f ${koffi} ] || { echo "${koffi}: missing"; exit 1; }
            deps=$(${lib.getBin stdenv.cc.libc}/bin/ldd ${koffi} 2>&1) || { echo "${koffi}: $deps"; exit 1; }
            if grep -q "not found" <<< "$deps"; then echo "${koffi}:"; grep "not found" <<< "$deps"; exit 1; fi
            got=$(awk '$1 == "libvulkan.so.1"' <<< "$deps")
            got=''${got:-no libvulkan.so.1}
            [ "$(awk '{ print $3 }' <<< "$got" | xargs -r readlink -f)" = "$(readlink -f ${loader})" ] \
              || { echo "${koffi}: $got, not nixpkgs' Vulkan loader"; exit 1; }
            env -u LD_LIBRARY_PATH node ${probe} ${koffi} ${stub} expect-load
            tmp=$TMPDIR/koffi-no-vulkan.node
            cp ${koffi} "$tmp"
            chmod u+w "$tmp"
            patchelf --remove-needed libvulkan.so.1 "$tmp"
            env -u LD_LIBRARY_PATH node ${probe} "$tmp" ${stub} expect-fail
            rm -f "$tmp"
            echo "${koffi}: libvulkan.so.1 resolves and koffi loads Vulkan stub"
          ''
        ) speechApps
        + "touch $out"
      );

  # Upstream's worker starts, as the server starts it, and lists devices.
  speechWorker =
    t3:
    runCommand "${t3.name}-speech-worker" { nativeBuildInputs = [ nodejs_26 ]; } ''
      export HOME=$TMPDIR
      node ${speechScript}/speech-check.ts worker ${t3}/libexec/t3/t3
      touch $out
    '';

  # The packaged engine transcribes a spoken clip on the CPU, with the
  # release's pinned test model (a fixed-output download).
  speechSmoke =
    t3: name:
    let
      s = speechPin name;
      model = fetchurl {
        inherit (s) url sha256;
        name = s.filename;
      };
    in
    runCommand "${t3.name}-speech-smoke"
      {
        nativeBuildInputs = [
          nodejs_26
          pkgs.espeak-ng
        ];
      }
      ''
        export HOME=$TMPDIR
        espeak-ng -v en-us -s 150 -w clip.wav "hello world, testing one two three"
        node ${speechScript}/speech-check.ts transcribe ${t3}/libexec/t3/node_modules/transcribe-cpp ${model} clip.wav
        touch $out
      '';
in
{
  inherit speech-libs speech-model-pin koffi-vulkan;
  t3-speech-worker = speechWorker packages.t3-unwrapped;
  t3-nightly-speech-worker = speechWorker (packages.t3-unwrapped-nightly or null);
  t3-speech-smoke = speechSmoke packages.t3-unwrapped "t3";
  t3-nightly-speech-smoke = speechSmoke (packages.t3-unwrapped-nightly or null) "t3-nightly";
}
