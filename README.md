Launch test for Locked-In: installs an EAS *simulator* build on the newest iOS
runtime + newest iPhones (GitHub `xcode-27` image) and on the current iOS
(`macos-26`), launches it twice per device, fails if it is not still running
45 s later or a crash report appears. Driven by `scripts/launch_test.py` in
Trainer-Connect. Source of truth lives in Trainer-Connect/tools/launch-test.
