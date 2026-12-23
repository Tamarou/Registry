# ABOUTME: Explains the git-zhi chain bundles kept here, written where refs/zhi/* could not be pushed.
# ABOUTME: Restore a bundle into a clone, then `git zhi sync` publishes the chain to the remote.

# git-zhi chain bundles

`tenant-nav-and-brand.bundle` holds the `refs/zhi/*` chain state (milestone
`tenant-nav-and-brand`, 42 issues) written by crochet:refinement on 2026-12-15
in a cloud session whose git proxy refused pushes of `refs/zhi/*`.

Restore it into a clone and publish it:

```bash
git fetch .zhi/tenant-nav-and-brand.bundle 'refs/zhi/*:refs/zhi/*'
git zhi list
git zhi sync --push
```

Once the chain is on the remote this file can be deleted.

`browser-protection.bundle` holds every `refs/zhi/*` ref as of 2026-12-23,
including the milestone `browser-protection` (17 open issues), refined and
reviewed but not started. Restore it the same way; it contains the older
milestone too.
