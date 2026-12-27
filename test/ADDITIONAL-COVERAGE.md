# Additional mainnet PST tests

These tests extend the accepted suite without changing application code, dependencies, or project configuration. They use the existing chain-1 fixture and the published ERC-6551 singleton runtime. All application calls reach the actual PST contracts; no calls or storage responses are mocked. Test actors, recipients, and funding are local fixtures, not deployment parameters.

| File | Additional guarantees |
| --- | --- |
| `CallbackAtomicity.t.sol` | Mint callbacks observe the committed fee, ownership, history, and cycle list. A buyer can bind, mint again, and forward both tiles in one transaction. Rejecting the outer receiver rolls back both mints, CREATE2 deployments, all account-list entries, bindings, transfers, and fees, and allows a clean retry. Transfer or rotation inside an account execution immediately revokes the old caller; a later revert restores control, history, digest, funds, and execution sequence. |
| `AccountFlowInvariants.t.sol` | Independent input/output ledgers cover all eight account slots of two tiles, including predeployment funding, forced donations, ordinary deposits, payable execution, full-balance spending, failed calls, operators, identity changes, transfers, and rotations. Each successful execution increments only its own counter. Treasury credit excludes forced ETH. Every random sequence finishes by selecting all sixteen accounts and withdrawing their entire retained balances. |
| `SerializationProperties.t.sol` | Valid generated DID and pointer strings survive a single JSON parse exactly; identity edits and holder transfers preserve the SVG and tile commitment. SVG base64 is independently decoded and checked against Foundry's encoder. Every suffix byte is tested against literal permitted alphabets. Maximum-length metadata and the archive remain readable after 256 identity edits. |
| `RevisionInvariants.t.sol` | Covers what the revision after independent review added. Random sequences of mints, nesting ahead of a mint, account selection, ERC-1155 receipt and spending, unwinding and exits, checked against a ledger. A metered contract holder fuzzes the half-gas rule of `isValidSignature`. Owner, signer and key-signature checks are tried at every gas limit across the passing threshold, one gas apart, with warm and cold accounts. |

The existing suite retains the deployment/code-hash, fixed terms, full lifetime supply, royalties, ERC-1271, cycle rejection, permanent exit, and other wallet-gas checks. The new callback suite also uses the supplied `WalletGas` helper for a nested paid mint and for an execution that transfers control.

## Invariant model

The five supplied discovery perspectives led to these concrete extensions:

- **Conservation:** account ETH plus successful outflows equals actual supplied ETH; treasury credit plus withdrawn mint fees remains exactly two mint fees. Forced donations remain separate from liabilities.
- **State transitions:** account selection and current holder independently determine control. Successful calls advance `state`; failed or unauthorized calls leave both funds and counters unchanged. Callback failure rolls back the entire transaction.
- **Round trips:** every live account can be selected again and emptied after arbitrary rotations and transfers. Serialized identifiers round-trip through a JSON parser; the base64 representation round-trips through an independent decoder and encoder.
- **Value extraction and liveness:** reentrant previous controllers and NFT operators cannot spend; unsuccessful payable calls refund the contribution; spending one wei beyond the balance fails. The end-of-sequence drain proves withdrawal liveness rather than merely checking balances.
- **Protocol properties:** all canonical account slots reject controlling NFTs, self-transfer clears token approval and advances the revision, and each metadata update preserves the immutable tile and original binding.

The account campaign uses three funded holders, a separate operator, a recipient, sixteen actual accounts, and eleven explicitly targeted handler actions. Ghosts accumulate supplied values, paid values, successful calls, holders, selected slots, and expected revision increments. A deterministic test exercises each handler branch before relying on random coverage. Inline settings are 256 invariant runs at depth 64; the contract's three invariants share those sequences. The finishing drain is excluded from randomized selectors and runs through `afterInvariant`.

The liveness property concerns live NFTs. It does not claim that balances survive voluntary permanent exit with an available controller; the existing exit tests cover that separate lifecycle. Neither these tests nor the fixture establish mainnet deployment, current external chain state, or treasury key custody.

## Behaviour added by the revision

The revision handler drives up to five tiles and eight actions, 192 runs at the profile's depth of 48. Its two invariants share those sequences.

- **ERC-1155 custody:** each account holds what it accepted less what its holder moved out. An account accepts exactly when it has a controller. Unselected, nested and exited accounts refuse single and batch receipt with `NoControl()`.
- **Exit:** `exit` and `burn` are refused exactly while one of the tile's accounts holds a live tile. No live tile is ever inside an exited tile's account, and exits leave the mint credit alone.
- **Liveness:** wherever a sequence stops, `afterInvariant` clears every live tile with ordinary holder calls: it moves nested tiles and ERC-1155 units out, then exits. A separate test seeds all eight accounts of a tile before its mint and shows its buyer can still empty them and exit.
- **Undecided signatures:** a completed answer counts whatever gas it used. A failed holder call is `0xffffffff` when cheap and `InsufficientGas()` when it used most of the gas. Shares between 40% and 60% are not asserted, since the holder and the account measure from different points.

The gas sweeps address one risk. The account reads `control` in a `try` and takes any failure as no controller, so a call that ran short and still returned would report a live tile's account as ownerless. No limit does. In altered copies the sweeps still passed with 5% of the gas held back from that read and failed with 8%. The EVM itself holds back 1/64, about 1.6%.

The new tests were also run against copies with one change each. Removing the exit check, checking only seven of the eight accounts, removing the control check from either ERC-1155 hook, and restoring the old 1/63 threshold each made at least one of them fail.

One state is deliberate in the model: a bound tile sent to the undeployed account of an unminted tile still counts that empty address as its controller, so its own account accepts assets until the outer account is deployed. The assets return with the tile once the outer tile's holder unwinds it. If the outer tile is never minted they stay there, like the tile itself.

## Run offline

Dependencies are already vendored. No additional downloads, RPC endpoint, keys, FFI, or environment mutation from Solidity are required. Use the assignment's seed:

```sh
FOUNDRY_FUZZ_SEED=0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e forge build --offline
FOUNDRY_FUZZ_SEED=0x1fa60499fe4c844ec6b885b0c16a800586f8310b04ffd6a1173c304ea719fa8e forge test --offline -vv
```

During the bounded contributor task, build outputs and cache can be kept under `test/scratch/` with `FOUNDRY_OUT=test/scratch/out` and `FOUNDRY_CACHE_PATH=test/scratch/cache`. Scratch files are not part of this deliverable. The forced-ETH helper deliberately uses a same-transaction CREATE/SELFDESTRUCT, which produces a compiler deprecation warning; no application bytecode contains that opcode.
