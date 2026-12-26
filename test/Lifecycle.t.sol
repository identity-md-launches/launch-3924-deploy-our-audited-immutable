// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry, TokenBound, IERC6551Registry} from "./Fixture.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

contract LifecycleTest is Fixture {
    uint256 private id;
    address private wallet;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 3);
        wallet = registry.createAccount(id, 0);
    }

    function testAllAccountsMatchSingletonAndRejectCyclesBeforeAndAfterDeployment() public {
        uint256 other = mintFor(bob, 2);
        for (uint256 i; i < registry.ACCOUNT_SLOTS(); ++i) {
            bytes32 salt = bytes32(i);
            address predicted = registry.account(other, salt);
            assertEq(
                predicted,
                IERC6551Registry(TokenBound.REGISTRY)
                    .account(address(implementation), salt, MAINNET, address(registry), other)
            );
            assertEq(predicted.code.length, 0);
            vm.prank(bob);
            vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
            registry.transferFrom(bob, predicted, other);
            assertEq(registry.createAccount(other, salt), predicted);
            assertEq(registry.createAccount(other, salt), predicted);
            assertEq(predicted.code.length, 173);
            (uint256 chain, address parent, uint256 number) = PSTAccount(payable(predicted)).token();
            assertEq(chain, MAINNET);
            assertEq(parent, address(registry));
            assertEq(number, other);
            vm.prank(bob);
            vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
            registry.safeTransferFrom(bob, predicted, other);
        }
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.createAccount(other, bytes32(uint256(8)));
    }

    function testOnlyHolderEvenForApprovedOperators() public {
        vm.startPrank(alice);
        registry.approve(bob, id);
        registry.setApprovalForAll(operator, true);
        vm.stopPrank();
        for (uint256 i; i < 2; ++i) {
            vm.prank(i == 0 ? bob : operator);
            vm.expectRevert(PSTRegistry.NotHolder.selector);
            registry.collapse(id, wallet, DID, EIN);
        }
        vm.startPrank(alice);
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.updateAccount(id, wallet);
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.updateDID(id, DID);
        vm.expectRevert(PSTRegistry.Unbound.selector);
        registry.updateEinPointer(id, EIN);
        vm.expectEmit(address(registry));
        emit PSTRegistry.Collapsed(id, alice, wallet, DID, EIN);
        vm.expectEmit(address(registry));
        emit PSTRegistry.MetadataUpdate(id);
        registry.collapse(id, wallet, DID, EIN);
        vm.expectRevert(PSTRegistry.AlreadyBound.selector);
        registry.collapse(id, wallet, WEB, EIN);
        vm.stopPrank();

        vm.startPrank(operator);
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        registry.updateDID(id, WEB);
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        registry.updateEinPointer(id, "ein:new");
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        registry.updateAccount(id, operator);
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        registry.exit(id);
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        registry.burn(id);
        vm.stopPrank();
        assertEq(registry.bindingCount(id), 1);
    }

    function testForgedWrongTokenWrongChainAndMissingAccount() public {
        address wrong = registry.createAccount(mintFor(bob, 2), 0);
        address missing = registry.account(id, bytes32(uint256(1)));
        IERC6551Registry singleton = IERC6551Registry(TokenBound.REGISTRY);
        address wrongChain = singleton.createAccount(address(implementation), 0, SEPOLIA, address(registry), id);
        address wrongImpl = singleton.createAccount(address(new PSTAccount()), 0, MAINNET, address(registry), id);
        address wrongCollection = singleton.createAccount(address(implementation), 0, MAINNET, address(this), id);
        address fake = makeAddr("copy");
        vm.etch(fake, wallet.code);
        address[8] memory bad = [address(0), bob, wrong, missing, wrongChain, wrongImpl, wrongCollection, fake];
        vm.startPrank(alice);
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(PSTRegistry.InvalidAccount.selector);
            registry.collapse(id, bad[i], DID, EIN);
        }
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.collapse(id, alice, DID, EIN);
        registry.collapse(id, wallet, DID, EIN);
        vm.expectRevert(PSTRegistry.InvalidAccount.selector);
        registry.updateAccount(id, wrong);
        vm.stopPrank();
        assertEq(registry.bindingCount(id), 1);
        assertEq(PSTAccount(payable(fake)).owner(), address(0));
    }

    function testAbsentRegistryOrImplementationFailsExplicitly() public {
        PSTRegistry missing = new PSTRegistry(operator);
        vm.prank(alice);
        missing.mint{value: FEE}(1);
        vm.expectRevert(PSTRegistry.RegistryUnavailable.selector);
        missing.createAccount(1, 0);
        vm.etch(TokenBound.REGISTRY, hex"6000");
        vm.expectRevert(PSTRegistry.RegistryUnavailable.selector);
        registry.createAccount(id, bytes32(uint256(1)));
    }

    function testCycleChecksAllTransfersAndRetiredAccount() public {
        bind(id);
        address other = address(bind(mintFor(bob, 1)));
        address next = registry.createAccount(id, bytes32(uint256(2)));
        vm.startPrank(alice);
        registry.setApprovalForAll(operator, true);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, wallet, id);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.safeTransferFrom(alice, wallet, id);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.safeTransferFrom(alice, wallet, id, hex"01");
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, other, id);
        registry.updateAccount(id, next);
        vm.stopPrank();
        vm.startPrank(operator);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, wallet, id);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, next, id);
        vm.stopPrank();
        assertEq(registry.ownerOf(id), alice);
        assertEq(registry.transitionCount(id), 3);
    }

    function testHistorySurvivesTransferIdentityChangeRotationAndExit() public {
        bytes32 initial = keccak256(abi.encode(registry.tile(id)));
        bind(id);
        address replacement = registry.createAccount(id, bytes32(uint256(7)));
        vm.expectEmit(address(registry));
        emit PSTRegistry.MetadataUpdate(id);
        vm.prank(alice);
        registry.transferFrom(alice, bob, id);
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.NotHolder.selector);
        registry.updateDID(id, WEB);

        vm.startPrank(bob);
        vm.expectRevert(PSTRegistry.AlreadyBound.selector);
        registry.collapse(id, replacement, WEB, EIN);
        vm.expectRevert(PSTRegistry.Unchanged.selector);
        registry.updateDID(id, DID);
        vm.expectRevert(PSTRegistry.Unchanged.selector);
        registry.updateEinPointer(id, EIN);
        vm.expectRevert(PSTRegistry.Unchanged.selector);
        registry.updateAccount(id, wallet);
        vm.expectEmit(address(registry));
        emit PSTRegistry.MetadataUpdate(id);
        registry.updateDID(id, WEB);
        vm.expectEmit(address(registry));
        emit PSTRegistry.MetadataUpdate(id);
        registry.updateEinPointer(id, "ein:relocated");
        vm.expectEmit(address(registry));
        emit PSTRegistry.MetadataUpdate(id);
        registry.updateAccount(id, replacement);
        vm.expectEmit(address(registry));
        emit PSTRegistry.ControlUnavailable(id, bob);
        registry.exit(id);
        vm.stopPrank();

        assertEq(registry.totalSupply(), 0);
        assertEq(registry.balanceOf(bob), 0);
        assertTrue(registry.controlUnavailable(id));
        assertTrue(registry.stateOf(id) == PSTRegistry.Phase.BOUND);
        assertEq(registry.transitionCount(id), 7);
        assertEq(registry.bindingCount(id), 4);
        assertEq(keccak256(abi.encode(registry.tile(id))), initial);
        assertEq(registry.bindingAt(id, 0).atDid, DID);
        assertEq(registry.bindingAt(id, 0).tbaAccount, wallet);
        assertEq(registry.bindingAt(id, 1).atDid, WEB);
        assertEq(registry.bindingAt(id, 1).einPointer, EIN);
        assertEq(registry.bindingAt(id, 2).einPointer, "ein:relocated");
        PSTRegistry.Binding memory last = registry.bindingOf(id);
        assertEq(last.tbaAccount, replacement);
        assertEq(last.salt, bytes32(uint256(7)));
        assertEq(last.chainId, MAINNET);
        assertEq(last.atDid, WEB);
        assertEq(last.einPointer, "ein:relocated");
        PSTRegistry.Transition memory movement = registry.transitionAt(id, 2);
        assertEq(movement.from, alice);
        assertEq(movement.to, bob);
        assertEq(movement.bindingVersion, 1);
        assertTrue(movement.kind == PSTRegistry.Change.Transfer);
        assertTrue(registry.transitionAt(id, 3).kind == PSTRegistry.Change.DID);
        assertTrue(registry.transitionAt(id, 4).kind == PSTRegistry.Change.Pointer);
        assertTrue(registry.transitionAt(id, 5).kind == PSTRegistry.Change.Account);
        assertTrue(registry.transitionAt(id, 6).kind == PSTRegistry.Change.Exit);
        vm.expectPartialRevert(IERC721Errors.ERC721NonexistentToken.selector);
        registry.ownerOf(id);
        vm.expectPartialRevert(IERC721Errors.ERC721NonexistentToken.selector);
        registry.tokenURI(id);
        vm.prank(bob);
        vm.expectPartialRevert(IERC721Errors.ERC721NonexistentToken.selector);
        registry.burn(id);
        assertEq(mintFor(alice, 0), id + 1);
    }

    function testIllegalStringsAndInvalidUpdateRollback() public {
        string[8] memory invalidDids = [
            "",
            "did:plc:",
            "did:web:",
            "did:ethr:a",
            "did:web:node/path",
            "did:plc:in valid",
            "did:web:a%22",
            "did:plc:--"
        ];
        string[6] memory invalidPointers = ["", "ein:", "EIN:a", "https://host", "ein:a#b", 'ein:a"b'];
        vm.startPrank(alice);
        for (uint256 i; i < invalidDids.length; ++i) {
            vm.expectRevert(PSTRegistry.InvalidDID.selector);
            registry.collapse(id, wallet, invalidDids[i], EIN);
        }
        for (uint256 i; i < invalidPointers.length; ++i) {
            vm.expectRevert(PSTRegistry.InvalidPointer.selector);
            registry.collapse(id, wallet, DID, invalidPointers[i]);
        }
        registry.collapse(id, wallet, WEB, "ein://tile/1?x=2&y=3");
        string memory longDid = string.concat("did:web:", repeat("b", 121));
        string memory longPointer = string.concat("ein:", repeat("a", 253));
        vm.expectRevert(PSTRegistry.InvalidDID.selector);
        registry.updateDID(id, longDid);
        vm.expectRevert(PSTRegistry.InvalidPointer.selector);
        registry.updateEinPointer(id, longPointer);
        vm.stopPrank();
        assertEq(registry.bindingCount(id), 1);
    }

    function testFuzzUnsafeByte(uint8 c) public {
        vm.assume(c < 33 || c == 34 || c == 92 || c == 60 || c == 62 || c >= 127);
        string memory unsafe = string(abi.encodePacked("a", c, "b"));
        vm.startPrank(alice);
        vm.expectRevert(PSTRegistry.InvalidDID.selector);
        registry.collapse(id, wallet, string.concat("did:web:", unsafe), EIN);
        vm.expectRevert(PSTRegistry.InvalidPointer.selector);
        registry.collapse(id, wallet, DID, string.concat("ein:", unsafe));
        vm.stopPrank();
        assertEq(registry.transitionCount(id), 1);
    }
}
