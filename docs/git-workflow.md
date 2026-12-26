# Git recovery and release workflow

The working repository uses `main` and its GitHub remote. Check the working tree and remote before committing. Use path-scoped staging or a separate checkout to preserve unrelated staged work. Keep OAuth clients, signing assets, test records, SQLite stores, and build output local. Use a GitHub no-reply address for commit and tag attribution if you keep your email address private.

## Publish a milestone

1. Review the proposed paths and commit contents, including untracked resources and both Xcode and SwiftPM build inputs. Inspect binary resources and check added content for credentials, account data, personal records, and local configuration.
2. Confirm the destination with `git remote get-url --push origin` and `gh repo view --json nameWithOwner,visibility,defaultBranchRef`. Fetch the remote and confirm the proposed update fast-forwards its default branch. Stop if the destination, visibility, branch, or existing release tag differs from what you expected.
3. Build from a clean checkout of the commits. Create the annotated release tag at the verified commit. Push explicit branch and tag refs and verify both the branch and the peeled tag on GitHub.

For example, when releasing 2.1.0 from the verified commit on local `main`:

```sh
git tag -a v2.1.0 -m "Eave 2.1.0 · Daily Intelligence"
git push --atomic origin refs/heads/main:refs/heads/main refs/tags/v2.1.0:refs/tags/v2.1.0
git ls-remote origin refs/heads/main refs/tags/v2.1.0 'refs/tags/v2.1.0^{}'
```

## Recover from a bundle

Verify a bundle with `git bundle verify /path/to/checkpoint.bundle`. Clone it to a new directory to inspect a complete checkpoint without changing the current checkout. Review the recovered branch and compare it with the existing history before integrating it. See the [Phase 0 verification log](phase-0.md) for the original local recovery and signing checks.
