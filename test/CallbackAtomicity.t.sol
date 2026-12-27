// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry, PSTAccount} from "./Fixture.sol";
import {WalletGas} from "./WalletGas.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @dev An actual buyer using its receiver hook to bind, mint again, and forward both tiles.
/// The real registry and singleton execute every operation, including the nested CREATE2s.
contract CascadingBuyer is IERC721Receiver {
    PSTRegistry public immutable registry;
    address public immutable recipient;
    uint256 public callbacks;
    uint256 private firstId;
    uint256 private creditBefore;
    bool private reject;

    constructor(PSTRegistry registry_, address recipient_) {
        registry = registry_;
        recipient = recipient_;
    }

    function buy(uint8 family, bool reject_) external payable returns (uint256) {
        require(callbacks == 0, "already used");
        require(msg.value == 2 * registry.MINT_FEE(), "two mint fees");
        firstId = registry.totalMinted() + 1;
        creditBefore = registry.pendingWithdrawals(registry.treasury());
        reject = reject_;
        return registry.mint{value: registry.MINT_FEE()}(family);
    }

    function onERC721Received(address, address from, uint256 id, bytes calldata) external returns (bytes4) {
        require(msg.sender == address(registry) && from == address(0), "not a mint");
        ++callbacks;
        require(registry.ownerOf(id) == address(this), "owner not committed");
        require(registry.totalMinted() == id, "serial not committed");
        require(registry.transitionCount(id) == 1, "history not committed");
        require(registry.stateOf(id) == PSTRegistry.Phase.UNBOUND, "mint must be unbound");
        require(
            registry.pendingWithdrawals(registry.treasury()) == creditBefore + callbacks * registry.MINT_FEE(),
            "fee not committed before callback"
        );
        for (uint256 slot; slot < 8; ++slot) {
            require(registry.tileOfAccount(registry.account(id, bytes32(slot))) == id, "cycle list incomplete");
        }
        address account = registry.createAccount(id, bytes32(uint256(7)));
        registry.collapse(id, account, "did:web:callback.example", "ein:callback/seat");
        if (id == firstId) registry.mint{value: registry.MINT_FEE()}(5);
        registry.transferFrom(address(this), recipient, id);
        return reject && id == firstId ? bytes4(0) : IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev The holder relinquishes control from inside execute's CALL, then tries to spend again.
contract ControlSwitchingHolder is IERC721Receiver {
    error RollBackSwitch(uint256 id);

    PSTRegistry public immutable registry;
    PSTAccount public immutable account;
    uint256 public immutable id;
    address private immutable driver;
    bytes public refused;
    uint256 public sequenceDuringCallback;

    constructor(PSTRegistry registry_, PSTAccount account_, uint256 id_) {
        registry = registry_;
        account = account_;
        id = id_;
        driver = msg.sender;
    }

    function run(address next, bool rotate, bool rollback) external returns (bytes memory) {
        require(msg.sender == driver, "driver only");
        return account.execute(address(this), 0, abi.encodeCall(this.switchControl, (next, rotate, rollback)), 0);
    }

    function switchControl(address next, bool rotate, bool rollback) external returns (uint256) {
        require(msg.sender == address(account), "account only");
        sequenceDuringCallback = account.state();
        if (rotate) registry.updateAccount(id, next);
        else registry.transferFrom(address(this), next, id);
        // Even a reentrant caller must have control at the moment of this second call.
        (bool ok, bytes memory reason) = address(account)
            .call(abi.encodeCall(PSTAccount.execute, (driver, address(account).balance, bytes(""), uint8(0))));
        require(!ok, "previous controller spent after relinquishing control");
        refused = reason;
        if (rollback) revert RollBackSwitch(id);
        return sequenceDuringCallback;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract CallbackAtomicityTest is Fixture, WalletGas {
    function testNestedMintSeesCommittedStateAndChargesEveryTile() public {
        CascadingBuyer buyer = new CascadingBuyer(registry, bob);
        uint256 before = bob.balance;
        uint256 first = buyer.buy{value: 2 * FEE}(3, false);
        assertEq(first, 1);
        assertEq(buyer.callbacks(), 2);
        assertEq(address(buyer).balance, 0);
        assertEq(registry.totalMinted(), 2);
        assertEq(registry.totalSupply(), 2);
        assertEq(registry.balanceOf(bob), 2);
        assertEq(registry.balanceOf(address(buyer)), 0);
        assertEq(registry.pendingWithdrawals(TREASURY), 2 * FEE);
        assertEq(address(registry).balance, 2 * FEE);
        assertEq(bob.balance, before, "forwarding a tile has no transfer tax");
        for (uint256 id = 1; id <= 2; ++id) {
            assertEq(registry.ownerOf(id), bob);
            assertEq(registry.bindingCount(id), 1);
            assertEq(registry.transitionCount(id), 3);
            PSTRegistry.Tile memory tile = registry.tile(id);
            assertEq(tile.tileId, id);
            assertEq(tile.layingOrder, id);
            assertEq(tile.tileFamily, id == 1 ? 3 : 5);
            address account = registry.account(id, bytes32(uint256(7)));
            assertEq(registry.bindingOf(id).tbaAccount, account);
            assertEq(PSTAccount(payable(account)).owner(), bob);
            PSTRegistry.Transition memory transfer = registry.transitionAt(id, 2);
            assertEq(uint256(transfer.kind), uint256(PSTRegistry.Change.Transfer));
            assertEq(transfer.actor, address(buyer));
            assertEq(transfer.bindingVersion, 1);
        }
    }

    function testOuterReceiverRejectionRevertsNestedMintsAccountsAndBindings() public {
        // Existing state must survive the failed transaction as well.
        uint256 existing = mintFor(alice, 2);
        bytes32 existingTile = keccak256(abi.encode(registry.tile(existing)));
        CascadingBuyer buyer = new CascadingBuyer(registry, bob);
        uint256 payerBefore = address(this).balance;
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(buyer)));
        buyer.buy{value: 2 * FEE}(4, true);
        assertEq(address(this).balance, payerBefore);
        assertEq(buyer.callbacks(), 0);
        assertEq(address(buyer).balance, 0);
        assertEq(registry.totalMinted(), 1);
        assertEq(registry.totalSupply(), 1);
        assertEq(registry.balanceOf(bob), 0);
        assertEq(registry.pendingWithdrawals(TREASURY), FEE);
        assertEq(address(registry).balance, FEE);
        assertEq(keccak256(abi.encode(registry.tile(existing))), existingTile);
        assertEq(registry.ownerOf(existing), alice);
        for (uint256 id = 2; id <= 3; ++id) {
            assertEq(registry.bindingCount(id), 0);
            assertEq(registry.transitionCount(id), 0);
            assertFalse(registry.controlUnavailable(id));
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
            registry.tile(id);
            for (uint256 slot; slot < 8; ++slot) {
                address predicted = registry.account(id, bytes32(slot));
                assertEq(predicted.code.length, 0, "nested CREATE2 survived outer revert");
                assertEq(registry.tileOfAccount(predicted), 0, "failed mint poisoned cycle list");
            }
        }
        // The same IDs and CREATE2 addresses remain usable after the failed transaction.
        assertEq(buyer.buy{value: 2 * FEE}(4, false), 2);
        assertEq(registry.totalMinted(), 3);
        assertEq(registry.pendingWithdrawals(TREASURY), 3 * FEE);
        assertEq(registry.ownerOf(2), bob);
        assertEq(registry.ownerOf(3), bob);
    }

    function testNestedMintAtWalletGas() public {
        CascadingBuyer buyer = new CascadingBuyer(registry, bob);
        assertSameAtWalletGas(alice, address(buyer), 2 * FEE, abi.encodeCall(buyer.buy, (uint8(5), false)));
        assertEq(registry.totalMinted(), 0, "gas comparison must restore state");
    }

    function _switchingHolder(uint256 funding)
        private
        returns (uint256 id, PSTAccount account, ControlSwitchingHolder holder)
    {
        id = mintFor(alice, 1);
        account = bind(id);
        holder = new ControlSwitchingHolder(registry, account, id);
        vm.prank(alice);
        registry.safeTransferFrom(alice, address(holder), id);
        (bool ok,) = address(account).call{value: funding}("");
        assertTrue(ok);
    }

    function testTransferInsideExecutionImmediatelyRevokesReentrantCaller() public {
        (uint256 id, PSTAccount account, ControlSwitchingHolder holder) = _switchingHolder(1 ether);
        uint256 receiverBefore = bob.balance;
        bytes memory result = holder.run(bob, false, false);
        assertEq(abi.decode(result, (uint256)), 1);
        assertEq(holder.sequenceDuringCallback(), 1, "sequence must commit before CALL");
        assertEq(holder.refused(), abi.encodeWithSelector(PSTAccount.NoControl.selector));
        assertEq(account.state(), 1);
        assertEq(registry.ownerOf(id), bob);
        assertEq(account.owner(), bob);
        assertEq(address(account).balance, 1 ether);
        assertEq(bob.balance, receiverBefore);
        vm.prank(bob);
        account.execute(bob, 1 ether, "", 0);
        assertEq(account.state(), 2);
        assertEq(bob.balance, receiverBefore + 1 ether);
    }

    function testRotationInsideExecutionImmediatelyDisablesOldAccount() public {
        (uint256 id, PSTAccount account, ControlSwitchingHolder holder) = _switchingHolder(1 ether);
        address next = registry.createAccount(id, bytes32(uint256(1)));
        holder.run(next, true, false);
        assertEq(holder.refused(), abi.encodeWithSelector(PSTAccount.NoControl.selector));
        assertEq(account.state(), 1);
        assertEq(account.owner(), address(0));
        assertEq(PSTAccount(payable(next)).owner(), address(holder));
        assertEq(registry.ownerOf(id), address(holder));
        assertEq(address(account).balance, 1 ether);
        assertEq(registry.bindingCount(id), 2);
    }

    /// forge-config: default.fuzz.runs = 256
    function testFuzzRevertingOuterExecutionRestoresControlAndHistory(bool rotate, uint96 amount, bytes32 challenge)
        public
    {
        uint256 funding = bound(amount, 0, 10 ether);
        (uint256 id, PSTAccount account, ControlSwitchingHolder holder) = _switchingHolder(funding);
        address next = rotate ? registry.createAccount(id, bytes32(uint256(2))) : bob;
        uint256 history = registry.transitionCount(id);
        bytes32 binding = keccak256(abi.encode(registry.bindingOf(id)));
        bytes32 digest = account.signatureDigest(challenge);
        vm.expectRevert(abi.encodeWithSelector(ControlSwitchingHolder.RollBackSwitch.selector, id));
        holder.run(next, rotate, true);
        assertEq(account.state(), 0);
        assertEq(account.owner(), address(holder));
        assertEq(registry.ownerOf(id), address(holder));
        assertEq(registry.transitionCount(id), history);
        assertEq(registry.bindingCount(id), 1);
        assertEq(keccak256(abi.encode(registry.bindingOf(id))), binding);
        assertEq(account.signatureDigest(challenge), digest);
        assertEq(address(account).balance, funding);
        assertEq(holder.refused().length, 0);
        assertEq(holder.sequenceDuringCallback(), 0);
        if (rotate) assertEq(PSTAccount(payable(next)).owner(), address(0));
    }

    function testExecutionThatTransfersControlAtWalletGas() public {
        (, PSTAccount account, ControlSwitchingHolder holder) = _switchingHolder(1 ether);
        assertSameAtWalletGas(
            address(holder),
            address(account),
            abi.encodeCall(
                PSTAccount.execute,
                (address(holder), uint256(0), abi.encodeCall(holder.switchControl, (bob, false, false)), uint8(0))
            )
        );
    }
}
