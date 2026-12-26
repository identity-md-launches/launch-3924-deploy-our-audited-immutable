// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry} from "./Fixture.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";

contract ContractHolder is IERC1271 {
    bytes32 public allowed;
    uint256 public mode;

    function configure(bytes32 digest, uint256 response) external {
        allowed = digest;
        mode = response;
    }

    function isValidSignature(bytes32 digest, bytes calldata signature) external view returns (bytes4) {
        if (mode == 1) revert();
        if (mode == 2) {
            assembly ("memory-safe") {
                mstore(0, 0x1626ba7e)
                return(28, 4)
            }
        }
        if (mode == 3) {
            assembly ("memory-safe") {
                mstore(0, 0x1626ba7e)
                revert(28, 4)
            }
        }
        if (digest == allowed && keccak256(signature) == keccak256("approved")) return this.isValidSignature.selector;
        return 0xffffffff;
    }
}

contract CallTarget {
    error Refused(uint256 reason);
    address public observed;

    function record(uint256 x) external payable returns (uint256) {
        if (x == 0) revert Refused(x);
        observed = msg.sender;
        return x + 1;
    }
}

contract Collectible is ERC721 {
    constructor(address initialHolder) ERC721("Test Collectible", "EX") {
        _mint(initialHolder, 1);
    }
}

contract AccountTest is Fixture {
    uint256 private id;
    PSTAccount private wallet;
    bytes32 private constant MESSAGE = keccak256("offline example challenge #1");
    bytes4 private constant VALID = 0x1626ba7e;
    bytes4 private constant INVALID = 0xffffffff;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 4);
        wallet = bind(id);
    }

    function signed(uint256 localTestKey, bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(localTestKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function testAccountInterfacesAndInertImplementation() public {
        assertTrue(wallet.supportsInterface(0x6faff5f1));
        assertTrue(wallet.supportsInterface(0x51945447));
        assertTrue(wallet.supportsInterface(VALID));
        assertTrue(wallet.supportsInterface(0x01ffc9a7));
        assertFalse(wallet.supportsInterface(INVALID));
        assertEq(implementation.owner(), address(0));
        assertEq(implementation.isValidSignature(MESSAGE, ""), INVALID);
        assertEq(implementation.isValidSigner(address(0), ""), INVALID);
        vm.expectRevert(PSTAccount.NoControl.selector);
        implementation.execute(bob, 0, "", 0);
        (bool ok,) = address(implementation).call{value: 1}("");
        assertFalse(ok);
        assertEq(wallet.owner(), alice);
        assertEq(wallet.isValidSigner(alice, ""), bytes4(0x523e3260));
        assertEq(wallet.isValidSigner(bob, ""), INVALID);
    }

    function initialDigest(uint256 chainId) private view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("PSTAccount"),
                keccak256("1"),
                chainId,
                address(wallet)
            )
        );
        bytes32 body =
            keccak256(abi.encode(keccak256("PSTMessage(bytes32 hash,uint256 revision)"), MESSAGE, uint256(2)));
        return keccak256(abi.encodePacked(hex"1901", domain, body));
    }

    function testMainnetRejectsSepoliaProofForSameAccountAndRevision() public view {
        assertEq(block.chainid, 1);
        assertEq(registry.ownerOf(id), alice);
        assertEq(registry.transitionCount(id), 2);
        assertEq(wallet.isValidSignature(MESSAGE, signed(ALICE_KEY, initialDigest(SEPOLIA))), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, signed(ALICE_KEY, initialDigest(MAINNET))), VALID);
    }

    function testDigestIndependentEncodingAndTransferRoundTrip() public {
        bytes32 expected = initialDigest(MAINNET);
        assertEq(wallet.signatureDigest(MESSAGE), expected);
        bytes memory old = signed(ALICE_KEY, expected);
        assertEq(wallet.isValidSignature(MESSAGE, old), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, signed(ALICE_KEY, MESSAGE)), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, signed(BOB_KEY, expected)), INVALID);
        vm.prank(alice);
        registry.transferFrom(alice, bob, id);
        assertEq(wallet.isValidSignature(MESSAGE, old), INVALID);
        assertEq(wallet.owner(), bob);
        assertEq(wallet.isValidSigner(alice, ""), INVALID);
        bytes memory fresh = signed(BOB_KEY, wallet.signatureDigest(MESSAGE));
        assertEq(wallet.isValidSignature(MESSAGE, fresh), VALID);
        vm.prank(bob);
        registry.transferFrom(bob, alice, id);
        assertEq(wallet.owner(), alice);
        assertEq(wallet.isValidSignature(MESSAGE, old), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, fresh), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, signed(ALICE_KEY, wallet.signatureDigest(MESSAGE))), VALID);
    }

    function testFuzzCorrectSignerWrongMessageAndOtherAccount(bytes32 message) public {
        PSTAccount second = bind(mintFor(alice, 0));
        bytes memory proof = signed(ALICE_KEY, wallet.signatureDigest(message));
        assertEq(wallet.isValidSignature(message, proof), VALID);
        assertEq(wallet.isValidSignature(~message, proof), INVALID);
        assertEq(second.isValidSignature(message, proof), INVALID);
    }

    function testRejectMalformedAndHighS() public view {
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        bytes memory badV = signed(ALICE_KEY, digest);
        badV[64] = 0;
        assertEq(wallet.isValidSignature(MESSAGE, badV), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, ""), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, new bytes(64)), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, new bytes(65)), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, new bytes(66)), INVALID);
        bytes memory highS = abi.encodePacked(bytes32(uint256(1)), bytes32(type(uint256).max), uint8(27));
        assertEq(wallet.isValidSignature(MESSAGE, highS), INVALID);
    }

    function testContractOwnerUses1271IncludingMalformedRevertAndRevocation() public {
        ContractHolder holder = new ContractHolder();
        vm.prank(alice);
        registry.transferFrom(alice, address(holder), id);
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        holder.configure(digest, 0);
        assertEq(wallet.isValidSignature(MESSAGE, "approved"), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, "rejected"), INVALID);
        assertEq(wallet.isValidSignature(~MESSAGE, "approved"), INVALID);
        for (uint256 mode = 1; mode <= 3; ++mode) {
            holder.configure(digest, mode);
            assertEq(wallet.isValidSignature(MESSAGE, "approved"), INVALID);
        }
        holder.configure(0, 0);
        assertEq(wallet.isValidSignature(MESSAGE, "approved"), INVALID);
    }

    function testRejectsWrongChainAndSelfOwnership() public {
        bytes memory sig = signed(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        vm.chainId(SEPOLIA);
        assertEq(wallet.isValidSignature(MESSAGE, sig), INVALID);
        assertEq(wallet.owner(), address(0));
        vm.chainId(MAINNET);
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, address(wallet), id);
        assertEq(wallet.owner(), registry.ownerOf(id));
        assertEq(wallet.isValidSignature(MESSAGE, sig), VALID);
    }

    function testNestedHolderCannotValidateEvenWithItsOwnValidSignature() public {
        // A later tile's address can receive the earlier NFT before it has code.
        // Deploy and bind that account to exercise both real control lookups.
        address future = registry.account(id + 1, 0);
        vm.prank(alice);
        registry.transferFrom(alice, future, id);
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        PSTAccount nested = bind(mintFor(bob, 0));
        assertEq(registry.ownerOf(id), address(nested));
        assertEq(address(nested), future);
        bytes memory sig = signed(BOB_KEY, nested.signatureDigest(digest));
        assertEq(nested.isValidSignature(digest, sig), VALID);
        assertEq(wallet.owner(), address(0));
        assertEq(wallet.isValidSigner(future, ""), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, sig), INVALID);
        vm.prank(bob);
        nested.execute(address(registry), 0, abi.encodeCall(registry.transferFrom, (future, bob, id)), 0);
        assertEq(wallet.owner(), bob);
        assertEq(wallet.isValidSignature(MESSAGE, signed(BOB_KEY, wallet.signatureDigest(MESSAGE))), VALID);
    }

    function testRetirementReactivationAndBurn() public {
        PSTAccount next = PSTAccount(payable(registry.createAccount(id, bytes32(uint256(1)))));
        assertEq(next.owner(), address(0));
        bytes memory first = signed(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        vm.prank(alice);
        registry.updateDID(id, WEB);
        assertEq(wallet.isValidSignature(MESSAGE, first), INVALID);
        first = signed(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        vm.prank(alice);
        registry.updateAccount(id, address(next));
        assertEq(next.owner(), alice);
        assertEq(wallet.owner(), address(0));
        assertEq(wallet.isValidSignature(MESSAGE, first), INVALID);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.signatureDigest(MESSAGE);
        vm.prank(alice);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.execute(bob, 0, "", 0);
        vm.prank(alice);
        registry.updateAccount(id, address(wallet));
        assertEq(wallet.owner(), alice);
        assertEq(wallet.isValidSignature(MESSAGE, first), INVALID);
        first = signed(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        vm.prank(alice);
        registry.burn(id);
        assertEq(wallet.owner(), address(0));
        assertEq(wallet.isValidSignature(MESSAGE, first), INVALID);
        vm.prank(alice);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.execute(bob, 0, "", 0);
        (bool ok,) = address(wallet).call{value: 1}("");
        assertFalse(ok);
    }

    function testReceivingAndMovingAnUnrelatedNFT() public {
        Collectible asset = new Collectible(alice);
        vm.prank(alice);
        asset.safeTransferFrom(alice, address(wallet), 1);
        assertEq(asset.ownerOf(1), address(wallet));
        vm.prank(alice);
        registry.transferFrom(alice, bob, id);
        vm.prank(bob);
        wallet.execute(address(asset), 0, abi.encodeCall(asset.transferFrom, (address(wallet), bob, 1)), 0);
        assertEq(asset.ownerOf(1), bob);
    }

    function testNestedMintAndTransferFromWalletAreRejected() public {
        vm.startPrank(alice);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        wallet.execute{value: FEE}(address(registry), FEE, abi.encodeCall(registry.mint, (1)), 0);
        registry.approve(address(wallet), id);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        wallet.execute(address(registry), 0, abi.encodeCall(registry.transferFrom, (alice, address(wallet), id)), 0);
        vm.stopPrank();
        assertEq(wallet.state(), 0);
        assertEq(registry.totalMinted(), 1);
        assertEq(registry.pendingWithdrawals(TREASURY), FEE);
        assertEq(registry.ownerOf(id), alice);
    }

    function testValueSentBeforeDeploymentRemainsUnderTheFirstBoundOwner() public {
        address future = registry.account(id, bytes32(uint256(7)));
        uint256 value = 1 gwei;
        (bool ok,) = future.call{value: value}("");
        assertTrue(ok);
        assertEq(registry.createAccount(id, bytes32(uint256(7))), future);
        assertEq(future.balance, value);
        PSTAccount other = PSTAccount(payable(future));
        vm.prank(bob);
        vm.expectRevert(PSTAccount.NoControl.selector);
        other.execute(bob, value, "", 0);
        vm.prank(alice);
        registry.updateAccount(id, future);
        uint256 before = alice.balance;
        vm.prank(alice);
        other.execute(alice, value, "", 0);
        assertEq(alice.balance, before + value);
        assertEq(future.balance, 0);
    }

    function testCallExecutionAuthorityAndRevertBubbling() public {
        CallTarget target = new CallTarget();
        (bool ok,) = address(wallet).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(address(wallet).balance, 1 ether);
        vm.prank(alice);
        registry.approve(operator, id);
        vm.prank(operator);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.execute(operator, 1 ether, "", 0);
        vm.startPrank(alice);
        for (uint8 i = 1; i < 4; ++i) {
            vm.expectRevert(PSTAccount.UnsupportedOperation.selector);
            wallet.execute(bob, 1 ether, "", i);
        }
        vm.expectRevert(PSTAccount.InvalidTarget.selector);
        wallet.execute(address(wallet), 0, "", 0);
        vm.expectRevert(abi.encodeWithSelector(CallTarget.Refused.selector, 0));
        wallet.execute(address(target), 1 ether, abi.encodeCall(CallTarget.record, (0)), 0);
        assertEq(wallet.state(), 0);
        assertEq(address(wallet).balance, 1 ether);
        bytes memory out = wallet.execute(address(target), 0.6 ether, abi.encodeCall(CallTarget.record, (8)), 0);
        assertEq(abi.decode(out, (uint256)), 9);
        assertEq(address(target).balance, 0.6 ether);
        assertEq(target.observed(), address(wallet));
        registry.transferFrom(alice, bob, id);
        vm.expectRevert(PSTAccount.NoControl.selector);
        wallet.execute(alice, 0.4 ether, "", 0);
        vm.stopPrank();
        uint256 before = bob.balance;
        vm.prank(bob);
        wallet.execute(bob, 0.4 ether, "", 0);
        assertEq(wallet.state(), 2);
        assertEq(bob.balance, before + 0.4 ether);
        assertEq(address(wallet).balance, 0);
    }
}
