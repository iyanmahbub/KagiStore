# Third-party notices

The native signing engine source in `Native/` is adapted from the MIT-licensed package
[`faroukbmiled/zsign`](https://github.com/faroukbmiled/zsign), branch `package`,
commit `2f6dc7aec937bb993c1c07384c25d391dc344c80`. The upstream MIT license and copyright notice are preserved in
[`LICENSE.zsign`](LICENSE.zsign).

KagiStore copyright headers identify local maintenance and modifications; they do not
replace the upstream license or claim authorship of the original implementation.

The native target uses the existing OpenSSL Swift package for its cryptographic API;
KagiStoreCore's Apple ID authentication also imports that module directly.
