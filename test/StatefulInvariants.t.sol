// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry, PSTAccount} from "./Fixture.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Three key-holding users, an operator and outsiders drive every holder action, every
///      refused action and value moving through accounts. Ghosts record each history entry and
///      binding the first time it appears so the invariants can prove both are append-only.
contract LifecycleHandler is Test {
    PSTRegistry private immutable registry;
    address public immutable operator;
    address[3] private users;
    uint256[3] private keys;

    uint256 public constant MAX_TILES = 10;
    uint256 public minted;
    uint256 public exited;
    uint256 public withdrawn;
    uint256 public refused;
    uint256 public signaturesAccepted;
    uint256 public signaturesRefused;

    mapping(uint256 => address) public holder;
    mapping(uint256 => address) public active;
    mapping(uint256 => bool) public gone;
    mapping(uint256 => bytes32) public tileHash;
    mapping(uint256 => bytes32[]) private _historyHashes;
    mapping(uint256 => bytes32[]) private _bindingHashes;
    mapping(address => uint256) public accountFunds;
    address[] public accounts;

    constructor(PSTRegistry r, address[3] memory users_, uint256[3] memory keys_, address operator_) {
        registry = r;
        users = users_;
        keys = keys_;
        operator = operator_;
        for (uint256 i; i < 3; ++i) {
            vm.deal(users_[i], 10 ether);
        }
    }

    // ----- ghost bookkeeping -------------------------------------------------------------------

    function historyLength(uint256 id) external view returns (uint256) {
        return _historyHashes[id].length;
    }

    function historyHash(uint256 id, uint256 k) external view returns (bytes32) {
        return _historyHashes[id][k];
    }

    function bindingLength(uint256 id) external view returns (uint256) {
        return _bindingHashes[id].length;
    }

    function bindingHash(uint256 id, uint256 k) external view returns (bytes32) {
        return _bindingHashes[id][k];
    }

    function accountCount() external view returns (uint256) {
        return accounts.length;
    }

    /// @dev Records new entries and requires exactly `transitions` and `bindings` of them.
    function _sync(uint256 id, uint256 transitions, uint256 bindings) private {
        uint256 n = registry.transitionCount(id);
        assertEq(n, _historyHashes[id].length + transitions, "transition count step");
        for (uint256 k = _historyHashes[id].length; k < n; ++k) {
            _historyHashes[id].push(keccak256(abi.encode(registry.transitionAt(id, k))));
        }
        uint256 b = registry.bindingCount(id);
        assertEq(b, _bindingHashes[id].length + bindings, "binding count step");
        for (uint256 k = _bindingHashes[id].length; k < b; ++k) {
            _bindingHashes[id].push(keccak256(abi.encode(registry.bindingAt(id, k))));
        }
    }

    function _user(uint256 seed) private view returns (address) {
        return users[seed % 3];
    }

    function _keyOf(address who) private view returns (uint256) {
        for (uint256 i; i < 3; ++i) {
            if (users[i] == who) return keys[i];
        }
        return 0;
    }

    /// @dev A live tile, or zero when there is none.
    function _live(uint256 seed) private view returns (uint256) {
        if (minted == 0) return 0;
        seed %= minted;
        for (uint256 j; j < minted; ++j) {
            uint256 id = (seed + j) % minted + 1;
            if (!gone[id]) return id;
        }
        return 0;
    }

    function _did(uint256 seed) private pure returns (string memory) {
        if (seed % 3 == 0) return "did:plc:ewvi7nxzyoun6zhxrhs64oiz";
        if (seed % 3 == 1) return "did:web:tiles.example";
        return "did:plc:abc_DEF-9.x";
    }

    function _pointer(uint256 seed) private pure returns (string memory) {
        if (seed % 3 == 0) return "ein:line/aperiodic-01";
        if (seed % 3 == 1) return "ein:hat?seat=3&row=7";
        return "ein:~loop@ring+2";
    }

    // ----- holder actions ----------------------------------------------------------------------

    function mint(uint256 who, uint8 family) external {
        if (minted == MAX_TILES) return;
        address buyer = _user(who);
        uint256 before = registry.pendingWithdrawals(registry.treasury());
        vm.prank(buyer);
        uint256 id = registry.mint{value: 0.005 ether}(family % 6);
        assertEq(id, ++minted);
        assertEq(registry.pendingWithdrawals(registry.treasury()), before + 0.005 ether);
        holder[id] = buyer;
        tileHash[id] = keccak256(abi.encode(registry.tile(id)));
        assertEq(registry.tile(id).layingOrder, id);
        assertTrue(registry.stateOf(id) == PSTRegistry.Phase.UNBOUND);
        _sync(id, 1, 0);
    }

    function transfer(uint256 seed, uint256 toSeed, bool viaOperator) external {
        uint256 id = _live(seed);
        if (id == 0) return;
        address from = holder[id];
        address to = _user(toSeed);
        if (to == from) to = _user(toSeed % 3 + 1);
        address sender = from;
        if (viaOperator) {
            vm.prank(from);
            registry.setApprovalForAll(operator, true);
            sender = operator;
        }
        vm.prank(sender);
        registry.transferFrom(from, to, id);
        if (viaOperator) {
            vm.prank(from);
            registry.setApprovalForAll(operator, false);
        }
        holder[id] = to;
        _sync(id, 1, 0);
        PSTRegistry.Transition memory last = registry.transitionAt(id, registry.transitionCount(id) - 1);
        assertTrue(last.kind == PSTRegistry.Change.Transfer);
        assertEq(last.actor, sender);
        assertEq(last.from, from);
        assertEq(last.to, to);
    }

    function collapse(uint256 seed, uint8 slot, uint256 text) external {
        uint256 id = _live(seed);
        if (id == 0) return;
        address account = registry.createAccount(id, bytes32(uint256(slot % 8)));
        vm.prank(holder[id]);
        if (active[id] != address(0)) {
            vm.expectRevert(PSTRegistry.AlreadyBound.selector);
            registry.collapse(id, account, _did(text), _pointer(text));
            ++refused;
            return;
        }
        registry.collapse(id, account, _did(text), _pointer(text));
        active[id] = account;
        _remember(account);
        assertTrue(registry.stateOf(id) == PSTRegistry.Phase.BOUND);
        _sync(id, 1, 1);
    }

    function updateIdentity(uint256 seed, uint256 text, bool pointer) external {
        uint256 id = _live(seed);
        if (id == 0) return;
        if (active[id] == address(0)) {
            vm.prank(holder[id]);
            vm.expectRevert(PSTRegistry.Unbound.selector);
            registry.updateDID(id, _did(text));
            ++refused;
            return;
        }
        PSTRegistry.Binding memory current = registry.bindingOf(id);
        bool same = pointer
            ? keccak256(bytes(current.einPointer)) == keccak256(bytes(_pointer(text)))
            : keccak256(bytes(current.atDid)) == keccak256(bytes(_did(text)));
        vm.prank(holder[id]);
        if (same) vm.expectRevert(PSTRegistry.Unchanged.selector);
        if (pointer) registry.updateEinPointer(id, _pointer(text));
        else registry.updateDID(id, _did(text));
        if (same) {
            ++refused;
            _sync(id, 0, 0);
            return;
        }
        _sync(id, 1, 1);
        PSTRegistry.Binding memory next = registry.bindingOf(id);
        assertEq(next.tbaAccount, current.tbaAccount, "identity update moved the account");
    }

    function rotate(uint256 seed, uint8 slot) external {
        uint256 id = _live(seed);
        if (id == 0 || active[id] == address(0)) return;
        address account = registry.createAccount(id, bytes32(uint256(slot % 8)));
        vm.prank(holder[id]);
        if (account == active[id]) {
            vm.expectRevert(PSTRegistry.Unchanged.selector);
            registry.updateAccount(id, account);
            ++refused;
            return;
        }
        registry.updateAccount(id, account);
        active[id] = account;
        _remember(account);
        _sync(id, 1, 1);
    }

    function exit(uint256 seed, bool viaExit) external {
        uint256 id = _live(seed);
        if (id == 0) return;
        vm.prank(holder[id]);
        if (viaExit) registry.exit(id);
        else registry.burn(id);
        gone[id] = true;
        holder[id] = address(0);
        ++exited;
        _sync(id, 1, 0);
        assertTrue(registry.controlUnavailable(id));
    }

    // ----- value through accounts --------------------------------------------------------------

    function deposit(uint256 seed, uint96 amount) external {
        uint256 id = _live(seed);
        if (id == 0 || active[id] == address(0)) return;
        uint256 value = bound(amount, 0, 0.05 ether);
        address payer = _user(seed >> 8);
        vm.prank(payer);
        (bool ok,) = active[id].call{value: value}("");
        assertTrue(ok, "a bound live account refused value");
        accountFunds[active[id]] += value;
    }

    function spend(uint256 seed, uint96 amount, uint256 toSeed) external {
        uint256 id = _live(seed);
        if (id == 0 || active[id] == address(0)) return;
        address account = active[id];
        uint256 value = bound(amount, 0, account.balance);
        address to = _user(toSeed);
        vm.prank(holder[id]);
        PSTAccount(payable(account)).execute(to, value, "", 0);
        accountFunds[account] -= value;
    }

    function collect() external {
        address recipient = registry.treasury();
        uint256 owed = registry.pendingWithdrawals(recipient);
        vm.prank(recipient);
        if (owed == 0) {
            vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
            registry.withdraw();
            return;
        }
        uint256 before = recipient.balance;
        registry.withdraw();
        assertEq(recipient.balance - before, owed);
        withdrawn += owed;
    }

    // ----- refused actions ---------------------------------------------------------------------

    /// @dev Anybody but the holder, including an approved operator, is refused every holder action.
    function outsider(uint256 seed, uint256 who, uint8 action) external {
        uint256 id = _live(seed);
        if (id == 0) return;
        address stranger = who % 4 == 3 ? operator : _user(who);
        if (stranger == holder[id]) stranger = _user(who % 3 + 1);
        if (stranger == operator) {
            vm.prank(holder[id]);
            registry.approve(operator, id);
        }
        uint8 kind = action % 5;
        address first = registry.account(id, 0);
        address second = registry.account(id, bytes32(uint256(1)));
        vm.prank(stranger);
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        if (kind == 0) registry.collapse(id, first, _did(0), _pointer(0));
        else if (kind == 1) registry.updateDID(id, _did(1));
        else if (kind == 2) registry.updateEinPointer(id, _pointer(1));
        else if (kind == 3) registry.updateAccount(id, second);
        else registry.burn(id);
        if (stranger == operator) {
            vm.prank(holder[id]);
            registry.approve(address(0), id);
        }
        if (active[id] != address(0)) {
            vm.prank(stranger);
            vm.expectRevert(PSTAccount.NoControl.selector);
            PSTAccount(payable(active[id])).execute(stranger, 0, "", 0);
        }
        _sync(id, 0, 0);
        ++refused;
    }

    /// @dev Moving a tile into an account of any minted tile is refused: its own or another's,
    ///      deployed or not, selected or not, and also when the other tile has exited.
    function cycle(uint256 seed, uint256 other, uint8 slot, bool safe) external {
        uint256 id = _live(seed);
        if (id == 0) return;
        other = other % 2 == 0 ? id : bound(other, 1, minted);
        address target = slot % 9 == 8 && active[other] != address(0)
            ? active[other]
            : registry.account(other, bytes32(uint256(slot % 8)));
        address from = holder[id];
        vm.prank(from);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        if (safe) registry.safeTransferFrom(from, target, id);
        else registry.transferFrom(from, target, id);
        _sync(id, 0, 0);
        ++refused;
    }

    function badPayment(uint256 who, uint256 value, uint8 family) external {
        address buyer = _user(who);
        value = bound(value, 0, 0.02 ether);
        if (value == 0.005 ether) value = 0.005 ether + 1;
        vm.prank(buyer);
        vm.expectRevert(PSTRegistry.IncorrectFee.selector);
        registry.mint{value: value}(family % 6);
        ++refused;
    }

    /// @dev Signatures follow the current holder only. Not `view`: the invariant runner skips view functions.
    function signature(uint256 seed, bytes32 message, uint256 signerSeed) external {
        uint256 id = _live(seed);
        if (id == 0 || active[id] == address(0)) return;
        PSTAccount account = PSTAccount(payable(active[id]));
        bytes32 digest = account.signatureDigest(message);
        address signer = _user(signerSeed);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_keyOf(signer), digest);
        bytes4 answer = account.isValidSignature(message, abi.encodePacked(r, s, v));
        assertEq(answer, signer == holder[id] ? bytes4(0x1626ba7e) : bytes4(0xffffffff));
        if (signer == holder[id]) ++signaturesAccepted;
        else ++signaturesRefused;
    }

    function _remember(address account) private {
        for (uint256 i; i < accounts.length; ++i) {
            if (accounts[i] == account) return;
        }
        accounts.push(account);
    }
}

contract StatefulInvariantsTest is Fixture {
    LifecycleHandler private handler;
    address private carol;
    uint256 private constant CAROL_KEY = uint256(keccak256("PST synthetic unit test holder C"));

    function setUp() public override {
        super.setUp();
        carol = vm.addr(CAROL_KEY);
        handler = new LifecycleHandler(
            registry, [alice, bob, carol], [ALICE_KEY, BOB_KEY, CAROL_KEY], makeAddr("invariant operator")
        );
        handler.mint(0, 3);
        targetContract(address(handler));
        targetSender(makeAddr("invariant sender"));
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_feesAreHeldUntilWithdrawn() public view {
        uint256 minted = handler.minted();
        assertEq(registry.totalMinted(), minted);
        assertEq(registry.pendingWithdrawals(TREASURY), address(registry).balance);
        assertEq(address(registry).balance + handler.withdrawn(), minted * FEE);
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_supplyAndOwnership() public view {
        uint256 live = handler.minted() - handler.exited();
        assertEq(registry.totalSupply(), live);
        assertLe(registry.totalMinted(), registry.MAX_SUPPLY());
        assertEq(registry.balanceOf(alice) + registry.balanceOf(bob) + registry.balanceOf(carol), live);
        for (uint256 id = 1; id <= handler.minted(); ++id) {
            (address owner, address active, uint256 revision) = registry.control(id);
            assertEq(owner, handler.holder(id));
            assertEq(registry.controlUnavailable(id), handler.gone(id));
            assertEq(active, handler.gone(id) ? address(0) : handler.active(id));
            assertEq(revision, handler.historyLength(id));
        }
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_tilesHistoryAndBindingsArePermanent() public view {
        for (uint256 id = 1; id <= handler.minted(); ++id) {
            assertEq(keccak256(abi.encode(registry.tile(id))), handler.tileHash(id), "tile mutated");
            uint256 n = registry.transitionCount(id);
            assertEq(n, handler.historyLength(id));
            for (uint256 k; k < n; ++k) {
                assertEq(keccak256(abi.encode(registry.transitionAt(id, k))), handler.historyHash(id, k));
            }
            uint256 b = registry.bindingCount(id);
            assertEq(b, handler.bindingLength(id));
            for (uint256 k; k < b; ++k) {
                assertEq(keccak256(abi.encode(registry.bindingAt(id, k))), handler.bindingHash(id, k));
            }
            // Once bound, never unbound again.
            assertTrue((registry.stateOf(id) == PSTRegistry.Phase.BOUND) == (b != 0));
            assertTrue(registry.transitionAt(id, 0).kind == PSTRegistry.Change.Mint);
        }
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_noTileIsHeldByItsOwnAccounts() public view {
        for (uint256 id = 1; id <= handler.minted(); ++id) {
            address owner = handler.holder(id);
            if (owner == address(0)) continue;
            for (uint256 slot; slot < 8; ++slot) {
                address account = registry.account(id, bytes32(slot));
                assertTrue(owner != account, "tile held by its own account");
                assertEq(registry.tileOfAccount(account), id, "account list lost an entry");
            }
            assertEq(registry.tileOfAccount(owner), 0, "tile held by another tile's account");
            address active = handler.active(id);
            if (active != address(0)) {
                assertEq(PSTAccount(payable(active)).owner(), owner);
            }
        }
    }

    /// forge-config: default.invariant.runs = 128
    function invariant_accountFundsOnlyMoveByTheirHolder() public view {
        for (uint256 i; i < handler.accountCount(); ++i) {
            address account = handler.accounts(i);
            assertEq(account.balance, handler.accountFunds(account));
        }
    }
}
