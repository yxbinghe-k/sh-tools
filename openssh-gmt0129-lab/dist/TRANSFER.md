# Build kit download and verification

The full build kit is split into five GitHub-friendly parts because GitHub rejects individual Git files larger than 100 MB. Download all five files with the same `...tar.gz.part-` prefix into one directory, then reconstruct and verify the archive:

```sh
cat openssh-gmt0129-build-kit-10.6p2-20261213.tar.gz.part-* > openssh-gmt0129-build-kit-10.6p2-20261213.tar.gz
sha256sum -c openssh-gmt0129-build-kit-10.6p2-20261213.tar.gz.sha256
```

The expected SHA-256 is `adadf7056c961df74ecf692125e9329f27abaf7e40fc6be3e121ecfc9d6db485`. After verification, extract the archive and follow its `INSTALL.md` and `UPGRADE-DEPLOYMENT.md` instructions.
