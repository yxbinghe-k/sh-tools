# Build kit download and verification

The full build kit is split into five GitHub-friendly parts because GitHub rejects individual Git files larger than 100 MB. Download all five files with the same `...tar.gz.part-` prefix into one directory, then reconstruct and verify the archive:

```sh
cat openssh-gmt0129-build-kit-10.6p2-20261213.tar.gz.part-* > openssh-gmt0129-build-kit-10.6p2-20261213.tar.gz
sha256sum -c openssh-gmt0129-build-kit-10.6p2-20261213.tar.gz.sha256
```

The expected SHA-256 is `2b4a8e1450577a54ac4d92e68c552cd04e5014d3cc0df6bcb9649e89325a6331`. After verification, extract the archive and follow its `INSTALL.md` and `UPGRADE-DEPLOYMENT.md` instructions.
