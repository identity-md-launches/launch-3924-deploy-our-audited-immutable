// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTRegistry, PSTAccount} from "./Fixture.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Real forced ETH delivery, including on Cancun: created and destroyed in the same call.
/// This helper is not a launch application and cannot change the registry's accounting.
contract FlowDonation {
    constructor(address payable recipient) payable {
        selfdestruct(recipient);
    }
}

contract FlowRejector {
    error Declined(uint256 amount);

    receive() external payable {
        revert Declined(msg.value);
    }
}

/// @dev A ledger driven by inputs, not by reading back balances or execution counters.
/// All sixteen canonical accounts exist; inactive accounts start with genuine predeployment ETH.
contract AccountFlowHandler is Test {
    PSTRegistry public immutable registry;
    address public immutable recipient;
    address public immutable operator;
    FlowRejector private immutable rejector;
    address private immutable driver;
    address[3] private actors;
    PSTAccount[16] public accounts;
    uint256[16] public incoming;
    uint256[16] public outgoing;
    uint256[16] public executions;
    address[2] public holders;
    uint256[2] public selected;
    uint256[2] public revisions;
    uint256[2] public versions;
    uint256 public totalIncoming;
    uint256 public totalOutgoing;
    uint256 public donatedToRegistry;
    uint256 public treasuryPaid;
    uint256 public successfulCalls;
    uint256 public refusedCalls;
    uint256 public rotations;
    uint256 public transfers;
    uint256 public immutable recipientOpening;
    uint256 public immutable registryOpening;
    uint256 public immutable treasuryOpening;

    constructor(PSTRegistry registry_, address[3] memory actors_, address operator_, address recipient_) {
        driver = msg.sender;
        registry = registry_;
        actors = actors_;
        operator = operator_;
        recipient = recipient_;
        rejector = new FlowRejector();
        recipientOpening = recipient_.balance;
        registryOpening = address(registry_).balance;
        treasuryOpening = registry_.treasury().balance;
        for (uint256 i; i < 3; ++i) {
            vm.deal(actors_[i], 100 ether);
        }
        for (uint256 tile; tile < 2; ++tile) {
            address holder = actors_[tile];
            vm.prank(holder);
            assertEq(registry_.mint{value: 0.005 ether}(uint8(tile + 3)), tile + 1);
            holders[tile] = holder;
            for (uint256 slot; slot < 8; ++slot) {
                uint256 index = tile * 8 + slot;
                address predicted = registry_.account(tile + 1, bytes32(slot));
                uint256 opening = (index + 1) * 1 gwei;
                assertEq(predicted.code.length, 0);
                assertEq(predicted.balance, 0);
                vm.prank(holder);
                (bool ok,) = predicted.call{value: opening}("");
                assertTrue(ok);
                incoming[index] = opening;
                totalIncoming += opening;
                accounts[index] = PSTAccount(payable(registry_.createAccount(tile + 1, bytes32(slot))));
                assertEq(address(accounts[index]), predicted);
            }
            selected[tile] = tile == 0 ? 0 : 7;
            vm.prank(holder);
            registry_.collapse(
                tile + 1, address(accounts[tile * 8 + selected[tile]]), "did:web:flow.example", "ein:flow/initial"
            );
            revisions[tile] = 2;
            versions[tile] = 1;
        }
    }

    function balance(uint256 index) public view returns (uint256) {
        return incoming[index] - outgoing[index];
    }

    function deposit(uint256 tileSeed, uint96 amount) public {
        uint256 tile = tileSeed % 2;
        uint256 index = tile * 8 + selected[tile];
        uint256 value = bound(amount, 0, 0.2 ether);
        vm.prank(actors[(tileSeed >> 8) % 3]);
        (bool ok,) = address(accounts[index]).call{value: value}("");
        assertTrue(ok, "active account refused deposit");
        incoming[index] += value;
        totalIncoming += value;
    }

    function forceDeposit(uint256 seed, uint96 amount, bool toRegistry) public {
        uint256 value = bound(amount, 0, 0.2 ether);
        uint256 index = seed % 16;
        address to = toRegistry ? address(registry) : address(accounts[index]);
        vm.prank(actors[(seed >> 8) % 3]);
        new FlowDonation{value: value}(payable(to));
        if (toRegistry) {
            donatedToRegistry += value;
        } else {
            incoming[index] += value;
            totalIncoming += value;
        }
    }

    /// @dev Includes zero, the entire available balance, and partial spends; msg.value is independent.
    function execute(uint256 tileSeed, uint96 amount, uint96 contribution, uint8 edge) public {
        uint256 tile = tileSeed % 2;
        uint256 index = tile * 8 + selected[tile];
        uint256 supplied = bound(contribution, 0, 0.2 ether);
        uint256 available = balance(index) + supplied;
        uint256 value = edge % 3 == 0 ? 0 : edge % 3 == 1 ? available : bound(amount, 0, available);
        uint256 before = recipient.balance;
        vm.prank(holders[tile]);
        bytes memory returned = accounts[index].execute{value: supplied}(recipient, value, "", 0);
        assertEq(returned.length, 0);
        assertEq(recipient.balance - before, value);
        incoming[index] += supplied;
        outgoing[index] += value;
        totalIncoming += supplied;
        totalOutgoing += value;
        ++executions[index];
        ++successfulCalls;
    }

    function failedExecution(uint256 tileSeed, uint96 contribution, uint8 failure) public {
        uint256 tile = tileSeed % 2;
        uint256 index = tile * 8 + selected[tile];
        uint256 supplied = bound(contribution, 0, 0.2 ether);
        uint256 available = balance(index) + supplied;
        uint8 kind = failure % 3;
        address to = kind == 1 ? address(rejector) : recipient;
        uint256 value = kind == 0 ? available + 1 : available;
        uint8 operation = kind == 2 ? 1 : 0;
        uint256 holderBefore = holders[tile].balance;
        vm.prank(holders[tile]);
        (bool ok, bytes memory reason) = address(accounts[index]).call{value: supplied}(
            abi.encodeCall(PSTAccount.execute, (to, value, bytes(""), operation))
        );
        assertFalse(ok, "failed operation reported success");
        if (kind == 1) assertEq(reason, abi.encodeWithSelector(FlowRejector.Declined.selector, value));
        else if (kind == 2) assertEq(reason, abi.encodeWithSelector(PSTAccount.UnsupportedOperation.selector));
        else assertEq(reason.length, 0, "insufficient ETH must bubble the failed CALL");
        assertEq(holders[tile].balance, holderBefore, "failed payable call kept msg.value");
        assertEq(address(rejector).balance, 0);
        ++refusedCalls;
    }

    function unauthorizedExecution(uint256 tileSeed, uint96 contribution, bool approved) public {
        uint256 tile = tileSeed % 2;
        uint256 index = tile * 8 + selected[tile];
        address stranger = holders[tile] == actors[0] ? actors[1] : actors[0];
        if (approved) {
            stranger = operator;
            vm.prank(holders[tile]);
            registry.approve(operator, tile + 1);
        }
        uint256 supplied = bound(contribution, 0, 0.2 ether);
        uint256 before = stranger.balance;
        vm.prank(stranger);
        vm.expectRevert(PSTAccount.NoControl.selector);
        accounts[index].execute{value: supplied}(recipient, balance(index), "", 0);
        assertEq(stranger.balance, before);
        if (approved) {
            vm.prank(holders[tile]);
            registry.approve(address(0), tile + 1);
        }
        ++refusedCalls;
    }

    function inactiveAccount(uint256 seed, uint96 amount) public {
        uint256 tile = seed % 2;
        uint256 slot = (selected[tile] + 1 + (seed >> 8) % 7) % 8;
        PSTAccount account = accounts[tile * 8 + slot];
        uint256 value = bound(amount, 0, 0.2 ether);
        vm.prank(holders[tile]);
        (bool ok, bytes memory reason) = address(account).call{value: value}("");
        assertFalse(ok);
        assertEq(reason, abi.encodeWithSelector(PSTAccount.NoControl.selector));
        vm.prank(holders[tile]);
        vm.expectRevert(PSTAccount.NoControl.selector);
        account.execute(recipient, address(account).balance, "", 0);
        refusedCalls += 2;
    }

    function rotate(uint256 tileSeed, uint8 slotSeed) public {
        uint256 tile = tileSeed % 2;
        uint256 slot = slotSeed % 8;
        address next = address(accounts[tile * 8 + slot]);
        vm.prank(holders[tile]);
        if (slot == selected[tile]) {
            vm.expectRevert(PSTRegistry.Unchanged.selector);
            registry.updateAccount(tile + 1, next);
            ++refusedCalls;
            return;
        }
        registry.updateAccount(tile + 1, next);
        selected[tile] = slot;
        ++revisions[tile];
        ++versions[tile];
        ++rotations;
    }

    function transfer(uint256 tileSeed, uint256 who, bool approved) public {
        uint256 tile = tileSeed % 2;
        address from = holders[tile];
        address to = actors[who % 3];
        if (approved) {
            vm.prank(from);
            registry.approve(operator, tile + 1);
        }
        vm.prank(approved ? operator : from);
        registry.transferFrom(from, to, tile + 1);
        assertEq(registry.getApproved(tile + 1), address(0), "transfer did not clear approval");
        holders[tile] = to;
        ++revisions[tile];
        ++transfers;
    }

    function editIdentity(uint256 tileSeed, bool pointer) public {
        uint256 tile = tileSeed % 2;
        string memory suffix = vm.toString(revisions[tile] + 1);
        vm.prank(holders[tile]);
        if (pointer) registry.updateEinPointer(tile + 1, string.concat("ein:flow/", suffix));
        else registry.updateDID(tile + 1, string.concat("did:web:flow-", suffix));
        ++revisions[tile];
        ++versions[tile];
    }

    function cycle(uint256 tileSeed, uint256 destination, bool safe) public {
        uint256 tile = tileSeed % 2;
        address from = holders[tile];
        address to = address(accounts[destination % 16]);
        vm.prank(from);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        if (safe) registry.safeTransferFrom(from, to, tile + 1);
        else registry.transferFrom(from, to, tile + 1);
        ++refusedCalls;
    }

    function withdraw(bool outsider) public {
        address treasury = registry.treasury();
        uint256 owed = 0.01 ether - treasuryPaid;
        vm.prank(outsider ? actors[2] : treasury);
        if (outsider || owed == 0) {
            vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
            registry.withdraw();
            ++refusedCalls;
            return;
        }
        registry.withdraw();
        treasuryPaid += owed;
    }

    /// @dev Liveness after each random sequence: select each account and recover its entire balance.
    /// Explicit selector targeting below keeps this finishing operation out of the random action set.
    function drainAll() external {
        require(msg.sender == driver, "driver only");
        for (uint256 index; index < 16; ++index) {
            rotate(index / 8, uint8(index % 8));
            execute(index / 8, 0, 0, 1);
            assertEq(address(accounts[index]).balance, 0, "reactivated account cannot be emptied");
        }
    }
}

/// forge-config: default.invariant.runs = 256
/// forge-config: default.invariant.depth = 64
contract AccountFlowInvariantsTest is Fixture {
    AccountFlowHandler private handler;

    function setUp() public override {
        super.setUp();
        address flowOperator = makeAddr("account flow operator");
        vm.deal(flowOperator, 100 ether);
        handler = new AccountFlowHandler(
            registry, [alice, bob, makeAddr("account flow carol")], flowOperator, makeAddr("account flow recipient")
        );
        bytes4[] memory selectors = new bytes4[](11);
        selectors[0] = handler.deposit.selector;
        selectors[1] = handler.forceDeposit.selector;
        selectors[2] = handler.execute.selector;
        selectors[3] = handler.failedExecution.selector;
        selectors[4] = handler.unauthorizedExecution.selector;
        selectors[5] = handler.inactiveAccount.selector;
        selectors[6] = handler.rotate.selector;
        selectors[7] = handler.transfer.selector;
        selectors[8] = handler.editIdentity.selector;
        selectors[9] = handler.cycle.selector;
        selectors[10] = handler.withdraw.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
        targetSender(alice);
        targetSender(bob);
    }

    function invariant_accountsConserveETHAndFailedCallsRefundContributions() public view {
        uint256 held;
        for (uint256 index; index < 16; ++index) {
            uint256 actual = address(handler.accounts(index)).balance;
            assertEq(actual, handler.balance(index), "account ledger diverged");
            assertEq(actual + handler.outgoing(index), handler.incoming(index), "per-account conservation");
            held += actual;
        }
        assertEq(held + handler.totalOutgoing(), handler.totalIncoming(), "aggregate conservation");
        assertEq(handler.recipient().balance, handler.recipientOpening() + handler.totalOutgoing());
        assertEq(registry.pendingWithdrawals(TREASURY) + handler.treasuryPaid(), 0.01 ether);
        assertEq(
            address(registry).balance,
            handler.registryOpening() + registry.pendingWithdrawals(TREASURY) + handler.donatedToRegistry(),
            "forced surplus became a credit or a withdrawal"
        );
        assertEq(TREASURY.balance, handler.treasuryOpening() + handler.treasuryPaid());
    }

    function invariant_onlySuccessfulExecutionsIncrementState() public view {
        uint256 total;
        for (uint256 index; index < 16; ++index) {
            uint256 expected = handler.executions(index);
            assertEq(handler.accounts(index).state(), expected, "execution counter diverged");
            total += expected;
        }
        assertEq(total, handler.successfulCalls());
        for (uint256 tile; tile < 2; ++tile) {
            assertEq(registry.transitionCount(tile + 1), handler.revisions(tile));
            assertEq(registry.bindingCount(tile + 1), handler.versions(tile));
        }
    }

    function invariant_controlFollowsTheCurrentHolderAndSelectedSlotOnly() public view {
        for (uint256 tile; tile < 2; ++tile) {
            address holder = handler.holders(tile);
            uint256 active = tile * 8 + handler.selected(tile);
            (address actual, address account, uint256 revision) = registry.control(tile + 1);
            assertEq(actual, holder);
            assertEq(account, address(handler.accounts(active)));
            assertEq(revision, handler.revisions(tile));
            for (uint256 slot; slot < 8; ++slot) {
                uint256 index = tile * 8 + slot;
                PSTAccount wallet = handler.accounts(index);
                assertEq(wallet.owner(), index == active ? holder : address(0));
                assertEq(wallet.isValidSigner(holder, ""), index == active ? bytes4(0x523e3260) : bytes4(0xffffffff));
                assertEq(wallet.isValidSigner(handler.operator(), ""), bytes4(0xffffffff));
            }
        }
    }

    function afterInvariant() public {
        handler.drainAll();
        assertEq(handler.totalIncoming(), handler.totalOutgoing(), "funds remain after all slots are reactivated");
        invariant_accountsConserveETHAndFailedCallsRefundContributions();
        invariant_onlySuccessfulExecutionsIncrementState();
        invariant_controlFollowsTheCurrentHolderAndSelectedSlotOnly();
    }

    /// @dev A deterministic reachability witness: the model exercises successful and failed actions.
    function testEveryHandlerBranchAndAllSixteenAccountBalances() public {
        handler.deposit(0, 1 ether);
        handler.forceDeposit(3, 1 wei, false);
        handler.forceDeposit(0, 1 ether, true);
        handler.execute(0, 0, 1 ether, 0);
        handler.execute(0, 1 wei, 1 wei, 2);
        for (uint8 kind; kind < 3; ++kind) {
            handler.failedExecution(0, 1 wei, kind);
        }
        handler.unauthorizedExecution(0, 1 wei, false);
        handler.unauthorizedExecution(1, 1 wei, true);
        handler.inactiveAccount(0, 1 wei);
        handler.rotate(0, 0);
        handler.rotate(0, 7);
        handler.transfer(0, 0, false); // self-transfer still changes the authorization revision
        handler.transfer(0, 1, true);
        handler.transfer(1, 2, false);
        handler.editIdentity(0, true);
        handler.editIdentity(1, false);
        handler.cycle(0, 15, false);
        handler.cycle(1, 0, true);
        handler.withdraw(true);
        handler.withdraw(false);
        handler.withdraw(false);
        assertGt(handler.successfulCalls(), 0);
        assertGt(handler.refusedCalls(), 0);
        assertGt(handler.rotations(), 0);
        assertGt(handler.transfers(), 0);
        invariant_accountsConserveETHAndFailedCallsRefundContributions();
        invariant_onlySuccessfulExecutionsIncrementState();
        invariant_controlFollowsTheCurrentHolderAndSelectedSlotOnly();
        afterInvariant();
    }
}
