---
name: celo-release-notes
description: Draft GitHub release notes for Celo core-contracts tags (core-contracts.vN, core-contracts.vN.pre-audit, core-contracts.vN.post-audit). Use when asked to write, draft or create a GitHub release for a core-contracts tag, to summarize which contracts or libraries changed between two releases, or when the user mentions release notes, release description, CR17, CR18, etc.
---

# Celo Core Contracts Release Notes

Draft the GitHub release description for a `core-contracts.v*` tag. The draft lists
only what reaches production: proxied core contracts and the libraries linked into
them.

## ⚠️ Never change GitHub without explicit permission

Every one of these is outward-facing and must be **explicitly approved by the user
for that specific action**, after they have seen the final text:

- `git push` of any tag or branch (including `git push --tags`)
- `gh release create`, `gh release edit`, `gh release delete`, uploading release assets
- creating, editing or commenting on PRs or issues

Rules:

- Approving one release is not approval for another. Approving a draft is not approval to publish it.
- Read-only calls (`gh release list/view`, `gh pr view`, `git ls-remote`, `git fetch`) are fine.
- Always pass `--verify-tag` to `gh release create`. It refuses to create a tag that is not already on the remote, so the command can never push a tag.
- If a tag exists only locally, stop and ask before pushing it.
- Write drafts to a scratch file and show them to the user. Ask "draft, published, or pre-release?" before creating anything.

## 1. Pick the tags

```bash
git fetch --tags origin
git tag -l 'core-contracts.v*' --sort=v:refname | tail -20
git ls-remote --tags origin 'core-contracts.v<N>*'   # is the tag on GitHub?
gh release list --limit 20 | grep -i core-contracts  # which tags already have releases
```

- Compare against the previous **released** tag (`core-contracts.v<N-1>`).
- Tags may be annotated. Use `git log -1 <tag>` to see the commit.

## 2. Find the changed `.sol` files and PRs

Run the compare script **from the repo root**. From `packages/protocol` (where
`yarn tags:compare` runs) the "PRs that made these changes" list comes out empty,
because the script passes repo-root paths to `git log`.

```bash
bash packages/protocol/scripts/bash/compare-git-tags.sh core-contracts.v<OLD> core-contracts.v<NEW>
```

Known limitations of that script:

- It drops every path containing "test", case-insensitive. That hides `Attestations.sol` and `FederatedAttestations.sol`. Check those two by hand.
- It does not drop interfaces, mocks, scripts, `contracts-0.5` proxies or out-of-scope contracts. Its output is a superset; filter it with step 3.

## 3. Decide what reaches production

A contract is in scope only if all of these hold (mirrors `scripts/foundry/make-release.ts`):

1. It is a core contract: `Registry` or a key of `CeloContractName` in `packages/protocol/lib/registry-utils.ts`.
2. It is proxied: a `<Name>Proxy.sol` exists.
3. It is not excluded for the release. Check both of these, at the new tag:
   - `packages/protocol/scripts/bash/contract-exclusion-regex.sh`: tests, mocks, `I*` interfaces, MultiSig, ReleaseGold, the fee-currency adapters, `GasSponsoredOFTBridge`, `SuperBridgeETHWrapper`, and more. Some entries depend on the old release number.
   - `packages/protocol/lib/compatibility/ignored-contracts-v9.ts`: the Mento contracts, and from CR18 on SortedOracles.

Version changes per contract:

```bash
H=.agent/skills/celo-release-notes/contract-versions.sh
$H core-contracts.v<OLD> > /tmp/old.txt
$H core-contracts.v<NEW> > /tmp/new.txt
join -a1 -a2 -e N/A -o 0,1.2,2.2 /tmp/old.txt /tmp/new.txt | awk '$2 != $3'
```

- `N/A ⇒ x` means the contract has no `getVersionNumber` at the old tag. Registry and Freezer got their first version in CR18.
- Cross-check against `packages/protocol/releaseData/versionReports/release<N>-report.json` when it exists.
- The authoritative list is the check-versions report: `yarn release:check-versions:foundry -a <OLD_TAG> -b <NEW_TAG>`. See the `celo-release` skill. It builds both tags, which is slow, so offer it rather than run it unasked.
- To confirm a contract is live on mainnet, call the Registry (proxy at `0x000000000000000000000000000000000000ce10`). This is a read-only call:

  ```bash
  cast call 0x000000000000000000000000000000000000ce10 'getAddressFor(bytes32)(address)' $(cast keccak <Name>) --rpc-url https://forno.celo.org
  ```

A changed file with **no version bump** still needs a look:
- If it is a library or base contract used by an in-scope contract, the change reaches production through that contract.
- If it is excluded (e.g. FeeCurrencyAdapter), it does not ship in this release. Mention it only if the user wants it.

## 4. Linked libraries

Only libraries with `public`/`external` functions are linked and deployed separately.
List the ones linked into in-scope contracts at the new tag:

```bash
git show <NEW_TAG>:packages/protocol/lib/linked-libraries.ts
```

This map spans compiler eras. Confirm that each library still has external
functions at the new tag. In CR18, `Signatures` and `AddressSortedLinkedList` became
internal-only and are no longer linked.

Diff each linked library, and the internal libraries it compiles in (e.g.
`LinkedList`, `SortedLinkedList`), against the copy the old tag actually imported.
Libraries carry no version number.

## 5. Classify each change

Diff each in-scope contract with comments, whitespace, `pragma` and `import` lines
stripped:

```bash
strip(){ sed -E 's://.*$::' | perl -0pe 's:/\*.*?\*/::gs' | grep -vE '^\s*(pragma|import)\b' | grep -vE '^\s*$' | sed -E 's/[[:space:]]+/ /g;s/^ //;s/ $//'; }
diff <(git show <OLD>:<old path> | strip) <(git show <NEW>:<new path> | strip)
```

Add a note in parentheses after each version line:

- `(only Solidity version upgrade)`: the version number is the only code change (recompile only).
- `(mostly Solidity version upgrade)`: mechanical compiler-migration changes only. Examples: SafeMath → native arithmetic, `now` → `block.timestamp`, `override`/`virtual`, `.length--` → `.pop()`, `function()` → `receive()`, inlined modifiers, `isOwner()` kept for ABI compatibility, guards that preserve the old behavior.
- no note: a real functional change. Describe it in the summary.

## 6. Write the draft

Match the style of the latest published releases (`gh release view core-contracts.v<N-1>`).

- Title: `Core Contracts Release <N>`. A pre-audit tag is published as a **pre-release** with the same title.
- The description is a **short summary with no PR links**. All PRs go in a list at the end.

```markdown
This is a Core Contracts release following the standard [release process](https://docs.celo.org/community/release-process/smart-contracts). <One or two sentences: what changed and why. Say if it is smaller than it looks.>

Updated contract(s):

`Name` : `a.b.c.d` ⇒ `a.b.c.d` (mostly Solidity version upgrade)

Updated library(ies):              <- from CR18 on; do not edit past releases

`Library` (linked by `Contract`) (mostly Solidity version upgrade)

Deprecated contract(s): N/A

Contracts created in this release but not part of core-contracts thus will not get released:
`Name`                             <- only if any

Audit: <link to PDF> | Security audit currently underway. (pre-audit)

Pull requests:
- <Title>: https://github.com/celo-org/celo-monorepo/pull/<n>
```

The PR list includes only PRs that changed `.sol` files, from step 2. Leave out the
merges of the previous release branch back into master, since those changes already
shipped.

## 7. Publish (only after explicit approval)

Show the final text, then wait for the user to approve this exact action:

```bash
gh release create <TAG> --verify-tag --title "Core Contracts Release <N>" --notes-file <file>               # full release (becomes Latest)
gh release create <TAG> --verify-tag --prerelease --title "Core Contracts Release <N>" --notes-file <file>  # pre-audit
gh release create <TAG> --verify-tag --draft --title "Core Contracts Release <N>" --notes-file <file>       # draft
```

Afterwards run `gh release view <TAG> --json name,isDraft,isPrerelease,url` and report the URL.

Never edit past releases unless the user asks for that specific edit.
