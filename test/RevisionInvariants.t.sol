// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry} from "./Fixture.sol";
import {Tokens1155} from "./Revision.t.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Random mints, nesting ahead of a mint, selection, ERC-1155 custody and exits. Every expectation
///      comes from this ledger, never from asking the contracts what they are about to do. Only
///      ordinary users act: whatever an account does goes through its own `execute`.
contract RevisionHandler is Test {
    uint256 public constant MAX_TILES = 5;
    uint256 public constant UNITS = 1_000_000;
    uint256 public constant UNIT_ID = 7;
    uint256 private constant NONE = type(uint256).max;

    PSTRegistry private immutable registry;
    Tokens1155 private immutable tokens;
    address public immutable bank;
    address[3] private users;

    uint256 public minted;
    uint256 public exits;
    uint256 public blockedExits;
    uint256 public nestings;
    uint256 public unwinds;
    uint256 public accepted;
    uint256 public refused;
    mapping(uint256 => bool) public exited;
    mapping(uint256 => address) public user; // who holds the tile, zero while it is nested
    mapping(uint256 => uint256) public container; // the tile whose account holds it, zero if a user does
    mapping(uint256 => uint256) public containerSlot;
    mapping(uint256 => uint256) public selected;
    mapping(uint256 => uint256[8]) private units;

    constructor(PSTRegistry registry_, Tokens1155 tokens_, address[3] memory users_, address bank_) {
        registry = registry_;
        tokens = tokens_;
        users = users_;
        bank = bank_;
        for (uint256 i; i < 3; ++i) {
            vm.deal(users_[i], 1 ether);
        }
        tokens_.mint(bank_, UNIT_ID, UNITS);
    }

    function unitsIn(uint256 id, uint256 slot) external view returns (uint256) {
        return units[id][slot];
    }

    function accountOf(uint256 id, uint256 slot) public view returns (PSTAccount) {
        return PSTAccount(payable(registry.account(id, bytes32(slot))));
    }

    /// @dev A nested tile's account has no controller once the outer account is deployed. Until then the
    ///      registry sees an ordinary empty address, which nobody can act for but which counts as a holder.
    function hasController(uint256 id, uint256 slot) public view returns (bool) {
        return !exited[id] && selected[id] == slot && (container[id] == 0 || container[id] > minted);
    }

    function holdsATile(uint256 id) public view returns (bool) {
        for (uint256 other = 1; other <= minted; ++other) {
            if (!exited[other] && container[other] == id) return true;
        }
        return false;
    }

    function pick(uint256 seed) private view returns (uint256) {
        return seed % minted + 1;
    }

    function mint(uint256 who, uint8 family) public {
        if (minted == MAX_TILES) return;
        address buyer = users[who % 3];
        vm.prank(buyer);
        uint256 id = registry.mint{value: 0.005 ether}(family % 6);
        assertEq(id, ++minted);
        user[id] = buyer;
        selected[id] = NONE;
        for (uint256 slot; slot < 8; ++slot) {
            registry.createAccount(id, bytes32(slot));
        }
    }

    function nestAhead(uint256 seed, uint256 ahead, uint8 slot) public {
        uint256 id = pick(seed);
        if (user[id] == address(0) || minted == MAX_TILES) return;
        uint256 outer = bound(ahead, minted + 1, MAX_TILES);
        address recipient = address(accountOf(outer, slot % 8));
        vm.prank(user[id]);
        registry.transferFrom(user[id], recipient, id);
        (user[id], container[id], containerSlot[id]) = (address(0), outer, slot % 8);
        ++nestings;
    }

    function transfer(uint256 seed, uint256 who) public {
        uint256 id = pick(seed);
        if (user[id] == address(0)) return;
        address to = users[who % 3];
        vm.prank(user[id]);
        registry.transferFrom(user[id], to, id);
        user[id] = to;
    }

    function choose(uint256 seed, uint8 slot) public {
        uint256 id = pick(seed);
        if (user[id] != address(0) && selected[id] != slot % 8) _choose(id, slot % 8);
    }

    function _choose(uint256 id, uint256 slot) private {
        address next = address(accountOf(id, slot));
        vm.prank(user[id]);
        if (selected[id] == NONE) registry.collapse(id, next, "did:web:exit.example", "ein:exit/one");
        else registry.updateAccount(id, next);
        selected[id] = slot;
    }

    /// @dev Single, batch and mint receipt by any account, selected or not, of live and exited tiles.
    function receiveUnits(uint256 seed, uint8 slotSeed, uint16 amount, uint8 kind) public {
        uint256 id = pick(seed);
        // Half of the attempts aim at the selected account, or most would be refusals.
        uint256 slot = slotSeed < 128 && selected[id] != NONE ? selected[id] : slotSeed % 8;
        address to = address(accountOf(id, slot));
        bytes memory data;
        if (kind % 2 == 0) {
            data = abi.encodeCall(tokens.safeTransferFrom, (bank, to, UNIT_ID, amount, "note"));
        } else {
            uint256[] memory ids = new uint256[](2);
            uint256[] memory amounts = new uint256[](2);
            (ids[0], ids[1]) = (UNIT_ID, UNIT_ID);
            (amounts[0], amounts[1]) = (amount / 2, amount - amount / 2);
            data = abi.encodeCall(tokens.safeBatchTransferFrom, (bank, to, ids, amounts, ""));
        }
        vm.prank(bank);
        (bool ok, bytes memory out) = address(tokens).call(data);
        if (hasController(id, slot)) {
            assertTrue(ok, "an account with a controller refused ERC-1155");
            units[id][slot] += amount;
            ++accepted;
        } else {
            assertFalse(ok, "an account nobody controls accepted ERC-1155");
            assertEq(out, abi.encodeWithSelector(PSTAccount.NoControl.selector));
            ++refused;
        }
    }

    function spendUnits(uint256 seed, uint16 amount, uint256 who) public {
        uint256 id = pick(seed);
        uint256 slot = selected[id];
        if (slot == NONE) return;
        address caller = users[who % 3];
        if (caller == user[id]) {
            _spend(id, slot, bound(amount, 0, units[id][slot]));
        } else {
            PSTAccount from = accountOf(id, slot);
            vm.prank(caller);
            vm.expectRevert(PSTAccount.NoControl.selector);
            from.execute(bank, 0, "", 0);
            ++refused;
        }
    }

    function _spend(uint256 id, uint256 slot, uint256 amount) private {
        PSTAccount from = accountOf(id, slot);
        vm.prank(user[id]);
        from.execute(
            address(tokens), 0, abi.encodeCall(tokens.safeTransferFrom, (address(from), bank, UNIT_ID, amount, "")), 0
        );
        units[id][slot] -= amount;
    }

    function unwind(uint256 seed) public {
        uint256 id = pick(seed);
        uint256 outer = container[id];
        if (outer == 0 || outer > minted || user[outer] == address(0)) return;
        _unwind(id);
    }

    function _unwind(uint256 id) private {
        uint256 outer = container[id];
        uint256 slot = containerSlot[id];
        if (selected[outer] != slot) _choose(outer, slot);
        PSTAccount from = accountOf(outer, slot);
        address to = user[outer];
        vm.prank(to);
        from.execute(address(registry), 0, abi.encodeCall(registry.transferFrom, (address(from), to, id)), 0);
        (user[id], container[id]) = (to, 0);
        ++unwinds;
    }

    function exit(uint256 seed, bool viaBurn) public {
        uint256 id = pick(seed);
        if (user[id] != address(0)) _exit(id, viaBurn);
    }

    function _exit(uint256 id, bool viaBurn) private {
        bool held = holdsATile(id);
        vm.prank(user[id]);
        if (held) vm.expectRevert(PSTRegistry.AccountHoldsTile.selector);
        if (viaBurn) registry.burn(id);
        else registry.exit(id);
        if (held) {
            ++blockedExits;
            return;
        }
        (exited[id], user[id]) = (true, address(0));
        ++exits;
    }

    /// @dev Not a random action. Wherever the sequence stopped, ordinary calls by the holders get every
    ///      live tile out of every account, recover the units its accounts hold, and exit it. A tile
    ///      nests only in a later serial, so going from the last to the first always reaches a user.
    function windDown() external returns (uint256 abandoned) {
        while (minted < MAX_TILES) {
            mint(minted, uint8(minted));
        }
        for (uint256 id = MAX_TILES; id != 0; --id) {
            if (!exited[id]) {
                assertTrue(user[id] != address(0), "a live tile is out of its holder's reach");
                for (uint256 inner = 1; inner < id; ++inner) {
                    if (!exited[inner] && container[inner] == id) _unwind(inner);
                }
                for (uint256 slot; slot < 8; ++slot) {
                    if (units[id][slot] == 0) continue;
                    if (selected[id] != slot) _choose(id, slot);
                    _spend(id, slot, units[id][slot]);
                }
                _exit(id, id % 2 == 0);
                assertTrue(exited[id], "a cleared tile cannot exit");
            }
            // What was still inside when its holder chose to exit earlier.
            for (uint256 slot; slot < 8; ++slot) {
                abandoned += units[id][slot];
            }
        }
    }
}

contract RevisionInvariantsTest is Fixture {
    RevisionHandler private handler;
    Tokens1155 private tokens;

    function setUp() public override {
        super.setUp();
        tokens = new Tokens1155();
        handler = new RevisionHandler(
            registry, tokens, [alice, bob, makeAddr("third exit holder")], makeAddr("ERC-1155 bank")
        );
        handler.mint(0, 0);
        handler.mint(1, 3);
        handler.choose(0, 2);
        bytes4[] memory actions = new bytes4[](8);
        actions[0] = handler.mint.selector;
        actions[1] = handler.nestAhead.selector;
        actions[2] = handler.transfer.selector;
        actions[3] = handler.choose.selector;
        actions[4] = handler.receiveUnits.selector;
        actions[5] = handler.spendUnits.selector;
        actions[6] = handler.unwind.selector;
        actions[7] = handler.exit.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: actions}));
        targetSender(makeAddr("revision sender"));
    }

    /// Units held by accounts equal what they accepted less what their holders moved out.
    /// forge-config: default.invariant.runs = 192
    function invariant_erc1155CustodyMatchesTheLedger() public view {
        uint256 sum = tokens.balanceOf(handler.bank(), 7);
        for (uint256 id = 1; id <= handler.minted(); ++id) {
            for (uint256 slot; slot < 8; ++slot) {
                uint256 held = handler.unitsIn(id, slot);
                assertEq(tokens.balanceOf(address(handler.accountOf(id, slot)), 7), held);
                sum += held;
            }
        }
        assertEq(sum, handler.UNITS());
    }

    /// forge-config: default.invariant.runs = 192
    function invariant_exitNeverStrandsATileOrTouchesTheFees() public view {
        uint256 minted = handler.minted();
        for (uint256 id = 1; id <= minted; ++id) {
            assertEq(registry.controlUnavailable(id), handler.exited(id));
            if (handler.exited(id)) {
                assertFalse(handler.holdsATile(id), "a live tile sits in an exited tile's account");
                (address gone, address active,) = registry.control(id);
                assertEq(gone, address(0));
                assertEq(active, address(0));
                continue;
            }
            uint256 outer = handler.container(id);
            address expected =
                outer == 0 ? handler.user(id) : address(handler.accountOf(outer, handler.containerSlot(id)));
            assertEq(registry.ownerOf(id), expected);
        }
        assertEq(registry.totalMinted(), minted);
        assertEq(registry.totalSupply(), minted - handler.exits());
        assertEq(registry.pendingWithdrawals(TREASURY), minted * FEE);
        assertEq(address(registry).balance, minted * FEE);
    }

    /// Nobody can use nesting to hold a tile, or the units in its accounts, back for good.
    function afterInvariant() public {
        windDownAndCheck();
    }

    function windDownAndCheck() private {
        uint256 abandoned = handler.windDown();
        assertEq(registry.totalSupply(), 0);
        assertEq(handler.exits(), handler.MAX_TILES());
        assertEq(tokens.balanceOf(handler.bank(), 7) + abandoned, handler.UNITS());
        assertEq(registry.pendingWithdrawals(TREASURY), handler.MAX_TILES() * FEE);
    }

    /// The random run means something only if each branch of the handler can be reached.
    function testEveryHandlerBranch() public {
        handler.receiveUnits(0, 0, 900, 0);
        handler.receiveUnits(0, 0, 101, 1);
        handler.receiveUnits(0, 133, 5, 1);
        assertEq(handler.accepted(), 2);
        assertEq(handler.refused(), 1);
        assertEq(handler.unitsIn(1, 2), 1001);
        handler.spendUnits(0, 1, 0);
        handler.spendUnits(0, 1, 1);
        assertEq(handler.unitsIn(1, 2), 1000);
        assertEq(handler.refused(), 2);
        handler.nestAhead(0, 3, 6);
        handler.mint(2, 5);
        assertEq(handler.container(1), 3);
        handler.receiveUnits(0, 0, 5, 0);
        assertEq(handler.refused(), 3, "a nested tile's account takes nothing");
        handler.exit(2, true);
        assertEq(handler.blockedExits(), 1);
        handler.exit(1, false);
        assertEq(handler.exits(), 1);
        handler.unwind(0);
        assertEq(handler.unwinds(), 1);
        handler.transfer(0, 1);
        assertEq(handler.user(1), bob);
        handler.exit(2, true);
        assertEq(handler.exits(), 2);
        windDownAndCheck();
    }

    /// The most one buyer can be handed: a stranger's tile waiting in each of the eight accounts.
    function testEightSeededAccountsCanAllBeClearedBeforeExit() public {
        uint256 first = registry.totalMinted() + 1;
        uint256 outer = first + 8;
        for (uint256 slot; slot < 8; ++slot) {
            assertEq(mintFor(alice, 0), first + slot);
        }
        for (uint256 slot; slot < 8; ++slot) {
            address future = registry.account(outer, bytes32(slot));
            vm.prank(alice);
            registry.transferFrom(alice, future, first + slot);
        }
        assertEq(mintFor(bob, 1), outer);
        for (uint256 slot; slot < 8; ++slot) {
            vm.prank(bob);
            vm.expectRevert(PSTRegistry.AccountHoldsTile.selector);
            registry.exit(outer);
            PSTAccount wallet = PSTAccount(payable(registry.createAccount(outer, bytes32(slot))));
            vm.startPrank(bob);
            if (slot == 0) registry.collapse(outer, address(wallet), DID, EIN);
            else registry.updateAccount(outer, address(wallet));
            wallet.execute(
                address(registry), 0, abi.encodeCall(registry.transferFrom, (address(wallet), bob, first + slot)), 0
            );
            vm.stopPrank();
        }
        vm.prank(bob);
        registry.exit(outer);
        assertTrue(registry.controlUnavailable(outer));
        for (uint256 slot; slot < 8; ++slot) {
            assertEq(registry.ownerOf(first + slot), bob);
        }
    }
}

/// @dev A wallet whose answer and gas use are set by the test. It never looks at the signature.
contract MeteredHolder {
    enum Answer {
        Accept,
        Refuse,
        Revert,
        RevertWithTheMagicWord,
        ReturnThreeBytes,
        DirtyMagicWord
    }

    Answer public answer;
    uint256 public sharePercent;

    function set(Answer answer_, uint256 sharePercent_) external {
        (answer, sharePercent) = (answer_, sharePercent_);
    }

    function isValidSignature(bytes32, bytes calldata) external view returns (bytes4) {
        uint256 keep = gasleft() * (100 - sharePercent) / 100;
        Answer kind = answer;
        while (gasleft() > keep) {}
        if (kind == Answer.Accept) return 0x1626ba7e;
        if (kind == Answer.Refuse) return 0xffffffff;
        assembly ("memory-safe") {
            mstore(0, shl(224, 0x1626ba7e))
            switch kind
            case 2 { revert(0, 0) }
            case 3 { revert(0, 32) }
            case 4 { return(0, 3) }
            default {
                mstore8(31, 1)
                return(0, 32)
            }
        }
    }
}

/// @dev Calls once at every gas limit, inside one transaction, so everything it reads stays warm.
contract GasSweeper {
    function sweep(address target, bytes calldata data, uint256 from, uint256 to)
        external
        view
        returns (uint256 reverted, uint256 same, uint256 different)
    {
        (bool good, bytes memory want) = target.staticcall(data);
        require(good, "reverts with gas to spare");
        for (uint256 limit = from; limit < to; ++limit) {
            (bool ok, bytes memory out) = target.staticcall{gas: limit}(data);
            if (!ok) ++reverted;
            else if (keccak256(out) == keccak256(want)) ++same;
            else ++different;
        }
    }
}

contract SignatureGasTest is Fixture {
    bytes32 private constant MESSAGE = keccak256("metered challenge");
    uint256 private id;
    PSTAccount private wallet;
    MeteredHolder private holder;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 4);
        wallet = bind(id);
        holder = new MeteredHolder();
    }

    /// A completed answer counts however much gas it took. A failed call is a refusal when it was cheap
    /// and undecided when it used most of the gas. Shares near one half are left out: the account
    /// measures from just before the call and the holder from inside it.
    /// forge-config: default.fuzz.runs = 512
    function testFuzzOnlyAnExpensiveFailureIsUndecided(uint8 kindSeed, uint256 share, uint256 limit, bytes calldata sig)
        public
    {
        vm.prank(alice);
        registry.transferFrom(alice, address(holder), id);
        MeteredHolder.Answer kind = MeteredHolder.Answer(kindSeed % 6);
        limit = bound(limit, 500_000, 5_000_000);
        share = bound(share, 0, 80);
        if (share > 40 && share < 60) share = share < 50 ? 40 : 60;
        holder.set(kind, share);

        (bool ok, bytes memory out) =
            address(wallet).staticcall{gas: limit}(abi.encodeCall(wallet.isValidSignature, (MESSAGE, sig)));
        bool failed = kind == MeteredHolder.Answer.Revert || kind == MeteredHolder.Answer.RevertWithTheMagicWord;
        if (failed && share >= 60) {
            assertFalse(ok, "running short was reported as a decision");
            assertEq(out, abi.encodeWithSelector(PSTAccount.InsufficientGas.selector));
            return;
        }
        assertTrue(ok, "a decided answer was withheld");
        assertEq(
            abi.decode(out, (bytes32)),
            bytes32(kind == MeteredHolder.Answer.Accept ? bytes4(0x1626ba7e) : bytes4(0xffffffff))
        );
    }

    // `control` is read in a `try`, and any failure there means "no controller". Running out of gas inside
    // it must leave too little to say so: a window of a few gas would be enough to report a live tile's
    // account as ownerless, and a search for the lowest passing limit can step over it. So these try
    // every limit, one gas apart, with the accounts warm and cold.

    function testOwnerIsNeverMissingAtAnyGasLimit() public {
        everyLimit(abi.encodeCall(wallet.owner, ()));
    }

    function testSignerIsNeverRefusedAtAnyGasLimit() public {
        everyLimit(abi.encodeCall(wallet.isValidSigner, (alice, "")));
    }

    function testKeySignatureIsNeverRefusedAtAnyGasLimit() public {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        everyLimit(abi.encodeCall(wallet.isValidSignature, (MESSAGE, abi.encodePacked(r, s, v))));
    }

    function everyLimit(bytes memory data) private {
        (uint256 reverted, uint256 same, uint256 different) = new GasSweeper().sweep(address(wallet), data, 500, 12_000);
        assertEq(different, 0, "a warm call answered something else for lack of gas");
        assertGt(reverted, 0);
        assertGt(same, 0);

        (bool good, bytes memory want) = address(wallet).staticcall(data);
        assertTrue(good);
        (reverted, same) = (0, 0);
        for (uint256 limit = 14_000; limit < 29_000; ++limit) {
            vm.cool(address(wallet));
            vm.cool(address(registry));
            vm.cool(address(implementation));
            (bool ok, bytes memory out) = address(wallet).staticcall{gas: limit}(data);
            if (!ok) {
                ++reverted;
                continue;
            }
            assertTrue(keccak256(out) == keccak256(want), "a cold call answered something else for lack of gas");
            ++same;
        }
        assertGt(reverted, 0);
        assertGt(same, 0);
    }
}
