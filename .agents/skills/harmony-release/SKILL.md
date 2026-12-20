---
name: harmony-release
description: Use for HMClash HarmonyOS upgrades, FlClash release comparisons, simulated merges, conflict and risk reports, release builds and real-device regression checks.
---

Read AGENTS.md, harmony/RELEASE.md, harmony/COMPATIBILITY.md, harmony/PLAN.md and harmony/release.json. Keep upstream tags immutable and match each gitlink to the selected upstream tree. Use the original FlClash sources, Huawei SDK declarations and actual hardware. Exclude other app ports and neighboring checkouts as references.

Choose the release path before merging. For a same-version revision, preserve the baseline, version name and version code. Increment the numeric revision in releaseTag, update the README links and skip the upstream merge. For an upgrade, follow the tag verification and merge steps in harmony/RELEASE.md. Check for renamed or removed submodules and asset paths before updating the overlays. Never advance the baseline just because compare found a newer tag.

Run `python harmony/release.py verify`, then `python harmony/release.py index` and `python harmony/release.py plan` from the repository root. The index reads every pinned blob. Use its platform and interaction line numbers as leads. Track manual review and device evidence separately. Plan includes compare and simulates the latest stable tag against committed HEAD using Git merge-tree. For an assessment alone, stop after reporting the results. Preserve the user's working files and index.

Read the fresh .build/upgrade.md and .build/upgrade.json. Verify the reported HEAD, baseline and target against Git before acting. Distinguish shared edits, Git conflicts and path-based risks. Report blockers, impacted areas and the recommended checks. Treat a failed command without fresh reports as an error. See harmony/RELEASE.md section 1 for exit codes. Re-run after resolving dirty state or changing the base. Never include uncommitted files by automatically committing or stashing them. If the target is already merged, skip the merge.

Before an authorized upgrade, inspect both ends of renames and all high-risk paths, including changed gitlinks. Plan does not inspect submodule internals. Resolve reported conflicts in the actual upgrade only when requested. Verify the resulting work independently of simulation. Run `python harmony/test_upgrade.py` when changing the planner.

Use `ohos` as the long-lived default branch and the source of all new HarmonyOS releases. Keep `main` aligned with upstream FlClash. Preserve uncommitted work and existing tags. Start with a clean, up-to-date `ohos`. Fetch the upstream stable tag `v<version>`, verify its commit against the comparison result, then merge the tag into `ohos` with `git merge --no-ff`. Keep existing Harmony changes when resolving conflicts.

Inspect changed protocols, Flutter and Dart constraints, submodule revisions, asset generation, storage migrations, Android service behavior and UI entry points. Resolve overlays in harmony/prepare.py against their original files. Update the lock, AppScope and build number. Verify that the pinned upstream commit is an ancestor of `ohos`. For an authorized release, build and tag the same validated `ohos` commit as `hmclash/v<version>` or `hmclash/v<version>+<revision>`.

Use the SDK selected by DEVECO_SDK_HOME. Run `python harmony/build.py` for a clean native rebuild and `python harmony/test_host.py` for the host suite. Scope iterations to affected tests. Keep signing confined to .build/app/ohos. For a provisioned device use `python harmony/build.py --signed --ipc-test` then `python harmony/device.py --require-ipc`. Never install over another bundle or uninstall to fix a signing mismatch. Default builds use SAFE_MODE. Only run the listener and VPN variants on hardware as described in harmony/PLAN.md. A running PID does not prove a rendered app, proxy traffic, or VPN.

Check .build/review.csv for changed or removed source paths. Record reviewed source hashes, behavior and open cases in harmony/reviews.json. Run `python harmony/test_release.py`. When authorized for physical VPN tests, use the two-policy procedure in harmony/PLAN.md, check each filtered log with harmony/traffic.py and independently verify cleanup. Remove the traffic probe from the installed build.

For changes to profile merging, geo resources or core loaders, follow the database regression procedure in harmony/PLAN.md. Check Concord GEOSITE category recovery, MMDB lookups and partial subscription URLs. Use the signed `--geo-test` build in an isolated sandbox and restore the regular development HAP afterwards.

Verify each affected route and transition on hardware with isolated fixtures. Check hot and cold launch, data persistence, permission refusal, network changes, service revoke, rapid start/stop, orientation and fold changes. Keep device identifiers, secrets, profiles and screenshots containing private information out of Git. Record unresolved differences, exact test outcomes and the active version in harmony/VALIDATION.md before advancing a release. Update the compatibility matrix when the public build differs from a signed test build.

This skill alone grants no publication authority. For an explicitly requested publication, follow harmony/RELEASE.md, target suyar/HMClash explicitly, and review the staged snapshot and unpacked public HAP separately. Keep local signatures and restricted test builds private. Verify the remote tag, Latest and asset digests after publication.

Write cumulative release notes for each application version. Before publishing a revision, save the previous stable notes and check the initial release and all revisions against tags, commits and validation records. Consolidate changes by feature, retain migration warnings and identify which builds were tested. Use only the current asset names, links and digests. Start a fresh history at the next application version.

After verifying a new stable release, follow section 6 of harmony/RELEASE.md. Read back the published notes and confirm they cover the full version before removing earlier releases. Keep only the most recently published stable Release for that application version. Preserve Git tags, other versions, drafts and prereleases. Verify the retained assets and tags after cleanup.
