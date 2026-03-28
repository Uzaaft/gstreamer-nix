{
  description = "GStreamer packaging workspace with explicit version selection";

  inputs = {
    nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0";
  };

  outputs = {
    self,
    nixpkgs,
    ...
  }: let
    lib = nixpkgs.lib;

    supportedSystems = [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
    ];

    versionsManifest = builtins.fromJSON (builtins.readFile ./versions.json);

    manifestReleaseYear = assert lib.assertMsg (versionsManifest ? releaseYear) "versions.json must define releaseYear";
      versionsManifest.releaseYear;

    gstreamerReleases = assert lib.assertMsg (versionsManifest ? releases) "versions.json must define releases";
      versionsManifest.releases;

    supportedGstreamerVersions = builtins.attrNames gstreamerReleases;

    manifestYearString = builtins.toString manifestReleaseYear;

    allReleaseDatesInManifestYear =
      builtins.all (
        version: builtins.substring 0 4 gstreamerReleases.${version}.released == manifestYearString
      )
      supportedGstreamerVersions;

    isStableVersion = version: let
      capture = builtins.match "^[0-9]+\\.([0-9]+)\\.[0-9]+$" version;
      minorString = assert lib.assertMsg (
        capture != null
      ) "versions.json release '${version}' must match MAJOR.MINOR.PATCH";
        builtins.elemAt capture 0;
      minor = builtins.fromJSON minorString;
    in
      minor == (builtins.div minor 2) * 2;

    allReleaseVersionsStable = builtins.all isStableVersion supportedGstreamerVersions;

    sortedVersionsBySemver = lib.sort lib.versionOlder supportedGstreamerVersions;

    defaultGstreamerVersion = assert lib.assertMsg (sortedVersionsBySemver != []) "versions.json releases cannot be empty";
    assert lib.assertMsg allReleaseDatesInManifestYear
    "versions.json releaseYear must match every releases.<version>.released year";
    assert lib.assertMsg allReleaseVersionsStable
    "versions.json releases must contain stable versions only";
      lib.last sortedVersionsBySemver;

    assertSupportedVersion = version: let
      available = builtins.concatStringsSep ", " supportedGstreamerVersions;
    in
      assert lib.assertMsg (builtins.hasAttr version gstreamerReleases)
      "Unsupported GStreamer version '${version}'. Supported versions: ${available}"; version;

    mkPkgsForSystem = system:
      import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };

    mkFormatterForSystem = system: (mkPkgsForSystem system).nixfmt;

    mkReleaseForVersion = version: let
      selectedVersion = assertSupportedVersion version;
      release = gstreamerReleases.${selectedVersion};
    in
      assert lib.assertMsg (
        release ? url && release ? hash && release ? released
      ) "versions.json release '${selectedVersion}' must define url, hash, and released"; release;

    mkGstreamerPackage = {
      pkgs,
      version,
    }: let
      selectedVersion = assertSupportedVersion version;
      release = mkReleaseForVersion selectedVersion;
      package = pkgs.gst_all_1.gstreamer.overrideAttrs (_: {
        version = selectedVersion;
        src = pkgs.fetchurl {
          inherit (release) url;
          hash = release.hash;
        };
      });
    in
      assert lib.assertMsg (
        package.version == selectedVersion
      ) "Failed to set GStreamer package version to '${selectedVersion}'"; package;

    mkVersionedAttrs = mkValue: lib.genAttrs supportedGstreamerVersions mkValue;

    forEachSupportedSystem = f: lib.genAttrs supportedSystems f;
  in {
    formatter = forEachSupportedSystem mkFormatterForSystem;

    packages = forEachSupportedSystem (
      system: let
        pkgs = mkPkgsForSystem system;
        versionedPackages = mkVersionedAttrs (
          version:
            mkGstreamerPackage {
              inherit pkgs version;
            }
        );
      in
        versionedPackages
        // {
          default = versionedPackages.${defaultGstreamerVersion};
        }
    );

    devShells = forEachSupportedSystem (
      system: let
        pkgs = mkPkgsForSystem system;
        versionedShells = mkVersionedAttrs (
          version: let
            release = mkReleaseForVersion version;
            gstreamerPackage = mkGstreamerPackage {
              inherit pkgs version;
            };
          in
            pkgs.mkShellNoCC {
              packages = [
                self.formatter.${system}
                pkgs.meson
                pkgs.ninja
                pkgs.pkg-config
                gstreamerPackage
              ];

              env = {
                GSTREAMER_VERSION = version;
                GSTREAMER_RELEASE_DATE = release.released;
                GSTREAMER_RELEASE_YEAR = manifestYearString;
              };
            }
        );
      in
        versionedShells
        // {
          default = versionedShells.${defaultGstreamerVersion};
        }
    );
  };
}
