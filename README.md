# Personal Superposition Token (PST)

This Foundry project prepares the [pinned PST release](https://github.com/identity-md-launches/launch-3916-build-test-independently-review/tree/2a76137807897ae00332a0afd594192c536edde9) for **Ethereum mainnet, chain ID 1**. [TokenBound](src/TokenBound.sol), [TileCard](src/TileCard.sol), the compiler profile and the libraries are byte-for-byte copies of that release. [PSTAccount](src/PSTAccount.sol) and [PSTRegistry](src/PSTRegistry.sol) are that release plus the three changes listed under [Changes from the pinned release](#changes-from-the-pinned-release), made after independent review, so their bytecode is no longer the audited Sepolia bytecode. The [ABIs](docs/abi) are regenerated from this build. The rehearsal and test suite target mainnet. [Verification results](REVIEW.md) include the build comparison and test runs.

The collection issues ERC-721 tiles. Each represents one unit of `$PLACE`. No ERC-20, liquidity pool, distributor, transfer tax, administrator, pause mechanism or upgrade mechanism exists. The paid public mint starts with zero issuance. The broader [design document](https://pds.ein.place/drop/launch-20261223/pst-spec.md) also describes a separate drop, founder allotment, live quote, mesh services and voting. Those are outside this two-contract launch.

## Launch handoff

The IdentityMD launch service deploys the following contracts in order through its factory. Send zero ETH to both constructors. Neither constructor calls another contract. No initializer, linking or post-deployment configuration is required.

| Order | Application | Constructor arguments |
| --- | --- | --- |
| 1 | [PSTAccount](src/PSTAccount.sol) | None |
| 2 | [PSTRegistry](src/PSTRegistry.sol) | One address, `$contract:PSTAccount` from step 1 |

The registry permanently stores the implementation address. **Never send funds or NFTs to the implementation.** It has no controller. The collection and factory have no right to spend a holder's account balance. [TokenBound](src/TokenBound.sol) and [TileCard](src/TileCard.sol) compile into the applications.

The manifest, independent review, attestation, final factory simulation and transaction belong to the separate launch process. The contracts use the executing chain ID for account derivation and signatures. The rehearsal enforces chain 1. The launch operator must also check this chain before submitting the factory transaction.

| Fixed term | Value |
| --- | --- |
| Name and symbol | `Personal Superposition Token` and `PST` |
| Lifetime issuance | 10,000 tiles, numbered 1 through 10,000, no reserved allocation |
| Place value | 1 for every tile |
| Exact mint fee | 0.005 ETH (5,000,000,000,000,000 wei) |
| Treasury and royalty recipient | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| [ERC-2981](https://eips.ethereum.org/EIPS/eip-2981) | 200 basis points, rounded down as `salePrice / 50` |
| [ERC-6551 registry](https://eips.ethereum.org/EIPS/eip-6551#registry) | `0x000000006551c19487814612e58FE06813775758` |
| Registry runtime Keccak-256 | `0xda1d5b06e579f9e42e59b00fbc22939896ecb38dc8830d40de0a2508fecd6735` |

### After launch

1. **Launch operator** — Confirm chain ID, transaction success and both receipt addresses. Verify source on the explorer with the pinned compiler settings and the actual constructor word. Check `accountImplementation()`, the fixed terms above and the ERC-6551 registry's code hash. Publish only verified deployment addresses. The factory, signer and treasury have no admin role.
2. **Treasury operator** — Monitor `pendingWithdrawals(treasury)` and call `withdraw()` from the treasury. Maintain control of the address and ensure any delegated wallet code accepts ETH. A failed payment restores the credit. There is no alternate recipient or recovery key.
3. **Marketplaces and indexers** — Use `royaltyInfo` to settle royalties voluntarily. Transfers never collect a fee. Index `TileLaid`, `Transfer`, `Collapsed`, `BindingRecorded`, `TransitionRecorded`, `ControlUnavailable` and [ERC-4906](https://eips.ethereum.org/EIPS/eip-4906) `MetadataUpdate` events. Re-read current control before relying on an earlier session.

### Changes from the pinned release

Independent review of the mainnet candidate reported three defects that cannot be repaired after an immutable deployment. Each is fixed in source here. **The requester should confirm that shipping these changes, instead of the release byte for byte, is what they want.** Reverting them restores the release hashes recorded in [REVIEW.md](REVIEW.md).

| File | Change | Why |
| --- | --- | --- |
| PSTAccount | `isValidSignature` reverts with `InsufficientGas()` when a failed call to a contract holder used more than half of the gas it was sent. The release used a 1/63 remainder test. | A holder behind a proxy or a signature module runs out of gas one frame further down and returns more than 1/63. The release then answered `0xffffffff` for a signature the holder accepts with more gas. |
| PSTAccount | `onERC1155Received` and `onERC1155BatchReceived` return their selectors while the account has a controller and revert `NoControl()` otherwise. `supportsInterface(0x4e2312e0)` is true. | ERC-1155 has no unchecked transfer, so without the hooks no account could ever receive one. |
| PSTRegistry | `burn` and `exit` revert with `AccountHoldsTile()` while any of the tile's eight supported accounts holds a PST tile. | Exit disables those accounts for good. A tile inside one would have lost its controller while the registry still reported it as controllable. |

No fee, supply, treasury, royalty, lifecycle or metadata rule changed. No admin, pause, upgrade or proxy was added.

## Tile lifecycle

1. Call `mint(uint8 tileFamily)` with the exact fee. The caller receives a safe mint in `UNBOUND`. The ID is both `tileId` and `layingOrder`. The family and geometry commitment are permanent. `totalMinted` counts lifetime issuance and `totalSupply` counts live tokens. Each mint credits the full payment to the treasury before the receiver callback. Withdrawal clears the credit before sending ETH. Pre-existing or forced ETH creates no credit and cannot be swept.
2. Predict an account with `account(tokenId, salt)`. Anyone can call `createAccount(tokenId, salt)` for a live token, repeatedly if needed. The eight allowed `bytes32` salts encode integers 0 through 7. The external ERC-6551 registry creates fixed-target ERC-1167 accounts on demand. Neither launch application is a proxy. Account creation grants no control.
3. Only `ownerOf(tokenId)` may call `collapse(tokenId, tbaAccount, atDid, einPointer)`. The registry requires the predicted address and exact deployed runtime for this chain, collection, token, implementation and salt. Success permanently sets the phase to `BOUND`, records the association and emits `Collapsed` and `MetadataUpdate`. Approved operators can transfer a tile but cannot directly bind, edit, spend or exit.
4. The current holder can append versions with `updateDID`, `updateEinPointer` and `updateAccount`. Each takes the token ID and the new value. The original binding survives every change. An ERC-721 transfer preserves the seat and immediately changes wallet control. It conveys no personal identity or ATProto credentials.
5. **Empty every account before exit.** Holder-only `burn(id)` and `exit(id)` permanently disable control without releasing the serial. Both revert with `AccountHoldsTile()` while any of the tile's eight supported accounts holds a PST tile. Select that account, move the tile out with `execute`, then exit. ETH, ERC-20s and other collections are not checked. `ownerOf` and `tokenURI` then revert. `tile`, `tileURI`, `stateOf`, `controlUnavailable`, bindings and transitions remain readable. Assets left in a disabled account can become inaccessible forever.

`control(id)` returns the ERC-721 holder, active account and revision. The revision is the transition count. Read zero-based entries with `transitionAt(id, index)` and `bindingAt(id, index)` up to their respective counts. A transition records the kind, actor, previous and next holders, and binding version. Version zero means unbound. Version n points to index n − 1. `bindingOf` returns the latest account, salt, chain, DID and pointer. The token contract, account implementation and singleton complete the descriptor.

### Ownership cycles and custody

The registry rejects transfers to the active wallet, protocol contracts, deployed standard ERC-6551 accounts and all eight predicted account addresses of every minted tile, including exited tiles. It records those addresses in `tileOfAccount` at mint. A tile can enter an undeployed supported account only before that account's tile is minted. Every such link therefore goes to a later serial, preventing a loop among supported accounts. The later tile cannot exit while it holds the earlier one. Its holder must select the account, which needs a collapse if the tile is still unbound, and move the tile out first. Nothing can be sent into those accounts after their tile is minted, so an exit cannot be held back for good.

**Check destinations before transfer.** The registry cannot recognize every empty address. An undeployed account with an unsupported salt or another implementation can strand a tile permanently without setting `controlUnavailable`. That includes the tile's own account at salt 8 or above: it can never be selected, so a tile sent there before the account is deployed is frozen exactly as at any dead address. CREATE2 addresses cannot be inverted, so the registry cannot refuse them. A future tile's undeployed account can acquire a tile before that future holder exists. Nested ERC-6551 holders cannot validate the inner wallet's signatures. External custodians can also lock assets. There is no rescue function.

### Identity and metadata

Use public seat identifiers only. The registry checks a conservative ASCII subset with at least one alphanumeric suffix character. Applications must separately check DID ownership, resolution, provenance, authentication and service availability. Mesh participation and personal identity remain independent of NFT ownership.

| Field | Prefix | Maximum, including prefix | Suffix |
| --- | --- | ---: | --- |
| AT DID | `did:plc:` or `did:web:` | 128 bytes | Letters, digits and `-_.:` |
| EIN pointer | `ein:` | 256 bytes | Same plus `/~@?=&+` |

Strip `data:application/json;utf8,` from `tokenURI(id)` and parse the JSON once. It includes `name`, `tile_id`, `layingOrder`, `tileFamily`, `words`, `place_value`, `state`, `holder_address`, `bound_key` (the TBA or null), `atDid`, `einPointer`, `controlUnavailable` and `image`. Only the SVG image uses base64. User text never enters the drawing. The renderer reads the latest association in constant time with respect to history length.

Families 0–5 are Penrose kite, Penrose dart, Pinwheel, ein-monotile Hat, Loop-tile and eintile words. The last cycles through 02–24 by serial. The pinned renderer generates the designs entirely on chain. Each geometry hash commits to the ABI-encoded family, label and path.

## Wallet integration

Use the PSTAccount ABI at the **selected TBA**. Verify `token()` and `control(id)`. `owner()` reads the current holder from the registry's ERC-721 ownership storage and checks active selection. Unselected, wrong-chain, nested and exited wallets have no controller. A replacement deactivates the previous account. A later holder can select it again. Before sale, review all eight addresses, assets and outstanding approvals. Recheck them at settlement as the seller can still change them before the transfer.

Only the live controller can call `execute(to, value, data, operation)`. Operation 0 performs CALL. Self-calls, zero targets and other operations revert. The account increments `state()` before calling and bubbles reverts. Check successful return data for application-specific failure. Active accounts can accept ETH, safe transfers of unrelated ERC-721 tokens and ERC-1155 transfers, batches and mints. An account without a controller refuses all of them. Forward gas for ETH payments. The 2,300-gas stipend of `send` or `transfer` cannot cover the control check.

For [ERC-1271](https://eips.ethereum.org/EIPS/eip-1271), sign `signatureDigest(hash)` and submit the original hash and proof to `isValidSignature(hash, proof)`. The EIP-712 domain uses `PSTAccount`, version `1`, the chain ID and account address. The type is `PSTMessage(bytes32 hash,uint256 revision)`. Each transition changes the revision, including a transfer back to an earlier holder. The account checks canonical 65-byte signatures against the current holder's key, then supports a code-bearing holder's own ERC-1271 policy. Success is `0x1626ba7e`, refusal is `0xffffffff`. A contract holder's check is forwarded all remaining gas. If that call fails after using more than half of it, the account cannot tell a refusal from running out of gas, in the holder or in a proxy or module below it, and reverts with `InsufficientGas()` instead of answering. A wallet that refuses by reverting is therefore reported as `0xffffffff` only when the caller sends at least twice what that revert costs, which the lowest non-reverting gas estimate does. One case stays with the holder: a wallet that itself catches a failed inner call, or gives it a fixed gas allowance, and then returns a refusal normally. The account sees an ordinary answer and passes it on. Relying contracts should send generous gas to signature checks.

Signature validation is read-only. The relying service must bind purpose, origin, account, DID, nonce and expiration to each challenge, consume it once and invalidate sessions after control changes. Contract owners determine their own signing policies.

## Reproduce locally

Install Foundry with solc 0.8.26 already available. All Solidity imports are vendored as ordinary files. The pinned profile uses Cancun, 200 optimizer runs, no metadata hash or CBOR, no FFI and no filesystem grants.

```sh
export FOUNDRY_FUZZ_SEED=0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e
forge build --offline --sizes
forge test --offline -vv
forge fmt --check
forge script script/Rehearse.s.sol:Rehearse --offline --chain 1
```

[Rehearse](script/Rehearse.s.sol) builds both contracts in one local call and rejects other chains. It never broadcasts. The rehearsal salts and addresses are local to the simulation. Offline tests install the published 571-byte singleton runtime. On an optional read-only mainnet fork the fixture requires the existing singleton and checks the network and code hash. With an archive RPC available to Foundry, use `forge test --fork-url "$MAINNET_RPC_URL" --fork-block-number 26717895 --no-storage-caching -vv` with the same seed. No endpoint or key is needed for the offline suite.

The pinned source includes [OpenZeppelin](lib/openzeppelin-contracts/LICENSE) ERC-721 and utilities, including the standalone Strings library, and [forge-std](lib/forge-std) for tests. The dependency files and their licenses are included under `lib/`.
