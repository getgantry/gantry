# apple/container 1.8.0

Released 2026-12-15T23:47:36Z — https://github.com/apple/container/releases/tag/1.8.0

---

## Highlights

⌨️ denotes breaking CLI changes.

👩‍💻 denotes breaking API changes.

- Security
  - [GHSA-f3rx-4p9r-fvwv](https://github.com/apple/containerization/security/advisories/GHSA-f3rx-4p9r-fvwv) - `EXT4Reader` does not bound extent entry counts or directory entry lengths against the data it reads
  - [GHSA-fq2f-w8p7-7j8r](https://github.com/apple/containerization/security/advisories/GHSA-fq2f-w8p7-7j8r) - `EXT4.Formatter.link` does not check the link count of the file being linked to
  - [GHSA-hj9w-fp82-qqgx](https://github.com/apple/containerization/security/advisories/GHSA-hj9w-fp82-qqgx) - `EXT4` xattr writer sizes attribute names in characters but writes them as bytes
  - [GHSA-r2h7-3mxx-q7xr](https://github.com/apple/containerization/security/advisories/GHSA-r2h7-3mxx-q7xr) - `EXT4Reader` trusts superblock, inode, extent and size fields that a container can write
    - [GHSA-pqjf-4j8f-r7vr](https://github.com/apple/container/security/advisories/GHSA-pqjf-4j8f-r7vr) - `EXT4Reader` loads a full inode from a short read, so `container export` can include process memory in the archive (addressed by the `r2h7` fix)
  - [GHSA-vvv4-4vrm-679w](https://github.com/apple/containerization/security/advisories/GHSA-vvv4-4vrm-679w) - EXT4.Formatter: denial of service due to unbounded recursion over deeply nested directories while unpacking a crafted image layer
  - [GHSA-wx9h-j5gg-mxqr](https://github.com/apple/containerization/security/advisories/GHSA-wx9h-j5gg-mxqr) - `EXT4.ExtendedAttribute.hash` force-unwraps the ASCII value of an attribute name before the name is checked
  - [GHSA-qc5q-w8wf-cxr2](https://github.com/apple/containerization/security/advisories/GHSA-qc5q-w8wf-cxr2) - `UnixSocketConfiguration.permissions` is ignored for host sockets relayed out of a container
  - [GHSA-wjrx-pwwp-2xw3](https://github.com/apple/container/security/advisories/GHSA-wjrx-pwwp-2xw3) - Cluster-admin kubeconfig written with world-readable permissions

## What's Changed
* Fix image prune docs and note volume size cap by @oddharsh in https://github.com/apple/container/pull/2450
* fix(os): close directory watcher descriptors after failed startup by @stephenlclarke in https://github.com/apple/container/pull/2126
* Add a container lifecycle hook for delete by @noah-thor in https://github.com/apple/container/pull/2455
* ci: bump softprops/action-gh-release from 3.0.3 to 3.0.4 in the github-actions group by @dependabot[bot] in https://github.com/apple/container/pull/2493
* Regenerate the README demo with VHS by @timsneath in https://github.com/apple/container/pull/2496
* Update macOS version requirement in README by @timsneath in https://github.com/apple/container/pull/2491
* Add workflow to welcome first-time contributors with a one-time comment that points to CONTRIBUTING.md by @michaelzhang114 in https://github.com/apple/container/pull/2584
* Accept port 1 when validating published port ranges by @devops-thiago in https://github.com/apple/container/pull/2580
* Treat empty existing kubeconfig file as missing by @wanjinhao1 in https://github.com/apple/container/pull/2480
* Make ordered journaling the default for named volumes by @adityabagchi24 in https://github.com/apple/container/pull/2588
* Move the export into place with rename() instead of deleting first by @devops-thiago in https://github.com/apple/container/pull/2589
* Fix range validation for volume and journal sizes. by @jglogan in https://github.com/apple/container/pull/2594
* ci: bump actions/github-script from 8.0.0 to 9.0.0 in the github-actions group by @dependabot[bot] in https://github.com/apple/container/pull/2586
* fix(k8s): fall back to legacy iptables by @stephenlclarke in https://github.com/apple/container/pull/2130
* Re-record the README demo GIF at a smaller size by @timsneath in https://github.com/apple/container/pull/2598
* [Runtime] Clean container rootfs and rw volumes periodically by @amanmaurya92 in https://github.com/apple/container/pull/2380
* Reject out-of-range memory sizes instead of trapping by @PratikDhanave in https://github.com/apple/container/pull/2602
* Make the runtime cleanup hook tests wait for the plugin to start by @jglogan in https://github.com/apple/container/pull/2618
* Clean up failed network creation and fail with a reason by @jglogan in https://github.com/apple/container/pull/2596
* Copy the file a kernel symlink points to into the bundle by @jglogan in https://github.com/apple/container/pull/2619
* Make builder debug opt-in. by @jglogan in https://github.com/apple/container/pull/2621
* ci: bump softprops/action-gh-release from 3.0.4 to 3.0.5 in the github-actions group by @dependabot[bot] in https://github.com/apple/container/pull/2622
* Add doc warning for using rw mounts with untrusted containers by @katiewasnothere in https://github.com/apple/container/pull/2625
* Add warning that container does not support App Sandbox clients by @katiewasnothere in https://github.com/apple/container/pull/2627
* Updates containerization dependency to 0.59.0. by @jglogan in https://github.com/apple/container/pull/2630
* Do not allow image load to clobber infra images by @katiewasnothere in https://github.com/apple/container/pull/2628
* Add --label filtering support to container ls (#2403) by @kavix in https://github.com/apple/container/pull/2435
* Build cluster-shim with the just-built container by @jglogan in https://github.com/apple/container/pull/2638
* Run the init image build and load under the container services script by @jglogan in https://github.com/apple/container/pull/2640
* Prevent image test flakes from `image ls` calls  by @katiewasnothere in https://github.com/apple/container/pull/2645
* Ensure kubeconfig is written with owner-only permissions by @katiewasnothere in https://github.com/apple/container/pull/2646
* Update image ls to not report non zero status when encountering an un… by @katiewasnothere in https://github.com/apple/container/pull/2647
* Updates containerization to 0.60.1. by @jglogan in https://github.com/apple/container/pull/2651

## New Contributors
* @oddharsh made their first contribution in https://github.com/apple/container/pull/2450
* @stephenlclarke made their first contribution in https://github.com/apple/container/pull/2126
* @devops-thiago made their first contribution in https://github.com/apple/container/pull/2580
* @wanjinhao1 made their first contribution in https://github.com/apple/container/pull/2480
* @amanmaurya92 made their first contribution in https://github.com/apple/container/pull/2380
* @PratikDhanave made their first contribution in https://github.com/apple/container/pull/2602
* @kavix made their first contribution in https://github.com/apple/container/pull/2435

**Full Changelog**: https://github.com/apple/container/compare/1.7.1...1.8.0

