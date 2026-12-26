// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Fixture, PSTAccount, PSTRegistry} from "./Fixture.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @dev A wallet with many owners: every check reads `width` never-written slots, then one key decides.
contract HeavyHolder is IERC1271 {
    address public immutable signer;
    uint256 public immutable width;
    mapping(bytes32 => uint256) private weights;

    constructor(address signer_, uint256 width_) {
        signer = signer_;
        width = width_;
    }

    function isValidSignature(bytes32 digest, bytes calldata signature) external view returns (bytes4) {
        uint256 sum;
        for (uint256 i; i < width; ++i) {
            sum += weights[keccak256(abi.encode(digest, i))];
        }
        (address recovered,,) = ECDSA.tryRecover(digest, signature);
        return recovered == signer && sum == 0 ? this.isValidSignature.selector : bytes4(0xffffffff);
    }
}

contract SpendsEverything {
    fallback() external {
        assembly ("memory-safe") {
            invalid()
        }
    }
}

contract NoSignatures {
    function ping() external pure returns (uint256) {
        return 1;
    }
}

contract ApprovesMarker is IERC1271 {
    function isValidSignature(bytes32, bytes calldata signature) external pure returns (bytes4) {
        return keccak256(signature) == keccak256("approved") ? this.isValidSignature.selector : bytes4(0xffffffff);
    }
}

contract StipendPayer {
    function withTransfer(address payable to) external payable {
        to.transfer(msg.value);
    }

    function withSend(address payable to) external payable returns (bool) {
        return to.send(msg.value);
    }

    function withCall(address payable to) external payable {
        (bool ok,) = to.call{value: msg.value}("");
        require(ok, "refused");
    }
}

/// @notice Findings of the independent review, each with the failing sequence it reported.
contract CrossTileTest is Fixture {
    uint256 private constant TILES = 6;

    function setUp() public override {
        super.setUp();
        for (uint256 i; i < TILES; ++i) {
            mintFor(i % 2 == 0 ? alice : bob, uint8(i));
        }
    }

    function testTwoTilesCannotBeLockedInEachOthersAccounts() public {
        uint256 a = 1;
        uint256 b = 3;
        address accountA = registry.account(a, 0);
        address accountB = registry.account(b, 0);
        assertEq(accountA.code.length + accountB.code.length, 0);
        vm.startPrank(alice);
        registry.setApprovalForAll(operator, true);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, accountB, a);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.safeTransferFrom(alice, accountB, a);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.safeTransferFrom(alice, accountB, a, hex"01");
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, accountA, b);
        vm.stopPrank();
        vm.startPrank(operator);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, accountB, a);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, accountA, b);
        vm.stopPrank();

        assertEq(registry.transitionCount(a), 1);
        assertEq(registry.transitionCount(b), 1);
        PSTAccount walletA = bind(a);
        PSTAccount walletB = bind(b);
        assertEq(address(walletA), accountA);
        assertEq(address(walletB), accountB);
        assertEq(walletA.owner(), alice);
        assertEq(walletB.owner(), alice);
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, accountB, a);
    }

    function testFuzzNoMintedTilesAccountReceivesATile(uint256 moved, uint256 target, uint256 slot, bool deployed)
        public
    {
        moved = bound(moved, 1, TILES);
        target = bound(target, 1, TILES);
        slot = bound(slot, 0, registry.ACCOUNT_SLOTS() - 1);
        address recipient = registry.account(target, bytes32(slot));
        assertEq(registry.tileOfAccount(recipient), target);
        if (deployed) registry.createAccount(target, bytes32(slot));
        address holder = registry.ownerOf(moved);
        vm.startPrank(holder);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(holder, recipient, moved);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.safeTransferFrom(holder, recipient, moved);
        vm.stopPrank();
        assertEq(registry.ownerOf(moved), holder);
        assertEq(registry.transitionCount(moved), 1);
    }

    function testAccountListIsWrittenAtMintAndKeptAfterExit() public {
        uint256 next = registry.totalMinted() + 1;
        address future = registry.account(next, bytes32(uint256(7)));
        assertEq(registry.tileOfAccount(future), 0);
        assertEq(registry.tileOfAccount(alice), 0);
        assertEq(registry.tileOfAccount(address(registry)), 0);
        assertEq(registry.tileOfAccount(address(implementation)), 0);
        assertEq(mintFor(bob, 5), next);
        for (uint256 slot; slot < registry.ACCOUNT_SLOTS(); ++slot) {
            assertEq(registry.tileOfAccount(registry.account(next, bytes32(slot))), next);
        }
        vm.prank(bob);
        registry.exit(next);
        assertEq(registry.tileOfAccount(future), next);
        vm.prank(alice);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.transferFrom(alice, future, 1);
    }

    function testAccountAddressCannotBuyATile() public {
        uint256 next = registry.totalMinted() + 1;
        address other = registry.account(2, bytes32(uint256(4)));
        address own = registry.account(next, bytes32(uint256(6)));
        vm.deal(other, 1 ether);
        vm.deal(own, 1 ether);
        vm.prank(other);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.mint{value: FEE}(0);
        vm.prank(own);
        vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
        registry.mint{value: FEE}(0);
        assertEq(registry.totalMinted(), next - 1);
        assertEq(registry.tileOfAccount(own), 0);
    }

    /// The list cannot know a tile that does not exist yet. Such a transfer nests the tile under the
    /// later tile's holder, and the later tile can never be sent back to close the chain.
    function testLaterTileCannotCloseAChainThroughAnEarlierOne() public {
        uint256 early = 1;
        uint256 late = registry.totalMinted() + 1;
        address lateAccount = registry.account(late, 0);
        vm.prank(alice);
        registry.transferFrom(alice, lateAccount, early);
        assertEq(mintFor(bob, 2), late);
        for (uint256 slot; slot < registry.ACCOUNT_SLOTS(); ++slot) {
            address back = registry.account(early, bytes32(slot));
            vm.prank(bob);
            vm.expectRevert(PSTRegistry.OwnershipCycle.selector);
            registry.transferFrom(bob, back, late);
        }
        PSTAccount wallet = bind(late);
        assertEq(address(wallet), lateAccount);
        assertEq(wallet.owner(), bob);
        vm.prank(bob);
        wallet.execute(address(registry), 0, abi.encodeCall(registry.transferFrom, (lateAccount, alice, early)), 0);
        assertEq(registry.ownerOf(early), alice);
    }
}

contract AccountRegressionTest is Fixture {
    uint256 private id;
    PSTAccount private wallet;
    bytes32 private constant MESSAGE = keccak256("session challenge");
    bytes4 private constant VALID = 0x1626ba7e;
    bytes4 private constant INVALID = 0xffffffff;

    function setUp() public override {
        super.setUp();
        id = mintFor(alice, 0);
        wallet = bind(id);
    }

    function signed(uint256 localTestKey, bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(localTestKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function testHolderWithDelegationDesignatorStillSignsWithItsKey() public {
        bytes memory proof = signed(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        bytes memory forged = signed(BOB_KEY, wallet.signatureDigest(MESSAGE));
        assertEq(wallet.isValidSignature(MESSAGE, proof), VALID);

        // EIP-7702: the account's code becomes 0xef0100 || delegate while its key keeps signing.
        vm.etch(alice, abi.encodePacked(hex"ef0100", address(new NoSignatures())));
        assertEq(alice.code.length, 23);
        assertEq(registry.ownerOf(id), alice);
        assertEq(wallet.owner(), alice);
        assertEq(wallet.signatureDigest(MESSAGE), keccak256(abi.encodePacked(hex"1901", domain(), message())));
        assertEq(wallet.isValidSignature(MESSAGE, proof), VALID);
        assertEq(wallet.isValidSignature(~MESSAGE, proof), INVALID);

        // The delegate's code as it runs at the holder's address: no ERC-1271 at all.
        vm.etch(alice, address(new NoSignatures()).code);
        assertEq(wallet.isValidSignature(MESSAGE, proof), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, forged), INVALID);
        assertEq(wallet.isValidSignature(MESSAGE, "approved"), INVALID);

        // A delegate with its own ERC-1271 policy is still asked when the key did not sign.
        vm.etch(alice, address(new ApprovesMarker()).code);
        assertEq(wallet.isValidSignature(MESSAGE, proof), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, "approved"), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, forged), INVALID);
    }

    function domain() private view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("PSTAccount"),
                keccak256("1"),
                MAINNET,
                address(wallet)
            )
        );
    }

    function message() private view returns (bytes32) {
        return keccak256(
            abi.encode(keccak256("PSTMessage(bytes32 hash,uint256 revision)"), MESSAGE, registry.transitionCount(id))
        );
    }

    function testContractHolderKeyShapedProofCannotBypassItsPolicy() public {
        HeavyHolder heavy = new HeavyHolder(bob, 0);
        vm.prank(alice);
        registry.transferFrom(alice, address(heavy), id);
        bytes32 digest = wallet.signatureDigest(MESSAGE);
        assertEq(wallet.isValidSignature(MESSAGE, signed(BOB_KEY, digest)), VALID);
        assertEq(wallet.isValidSignature(MESSAGE, signed(ALICE_KEY, digest)), INVALID);
    }

    /// A wallet sends about the lowest gas limit that does not revert. At no limit may a signature that
    /// is valid with gas to spare come back as a normal "invalid" answer.
    function testStarvedContractHolderRevertsInsteadOfAnsweringInvalid() public {
        HeavyHolder heavy = new HeavyHolder(bob, 40);
        vm.prank(alice);
        registry.transferFrom(alice, address(heavy), id);
        uint256 reverted;
        uint256 accepted;
        for (uint256 limit = 20_000; limit <= 200_000; limit += 1_000) {
            // A fresh challenge each time, so the holder's slots are cold on every attempt.
            bytes32 challenge = keccak256(abi.encode("challenge", limit));
            bytes memory proof = signed(BOB_KEY, wallet.signatureDigest(challenge));
            (bool ok, bytes memory out) =
                address(wallet).staticcall{gas: limit}(abi.encodeCall(wallet.isValidSignature, (challenge, proof)));
            if (!ok) {
                ++reverted;
                continue;
            }
            assertEq(abi.decode(out, (bytes32)), bytes32(VALID), "valid signature answered invalid at this gas limit");
            ++accepted;
        }
        assertGt(reverted, 0);
        assertGt(accepted, 0);
        // With gas to spare a refusal is still an answer, not a revert.
        bytes memory wrong = signed(ALICE_KEY, wallet.signatureDigest(MESSAGE));
        assertEq(wallet.isValidSignature(MESSAGE, wrong), INVALID);
    }

    function testHolderThatSpendsAllGasIsNotReportedAsARefusal() public {
        SpendsEverything sink = new SpendsEverything();
        vm.prank(alice);
        registry.transferFrom(alice, address(sink), id);
        vm.expectRevert(PSTAccount.InsufficientGas.selector);
        wallet.isValidSignature{gas: 300_000}(MESSAGE, "approved");
    }

    /// receive() looks up the holder, which cannot fit in the 2,300-gas stipend. Such a payer keeps its ether.
    function testStipendPayersAreRefusedAndLoseNothing() public {
        StipendPayer payer = new StipendPayer();
        vm.expectRevert();
        payer.withTransfer{value: 1 ether}(payable(address(wallet)));
        assertFalse(payer.withSend{value: 1 ether}(payable(address(wallet))));
        assertEq(address(wallet).balance, 0);
        assertEq(address(payer).balance, 1 ether);
        payer.withCall{value: 1 ether}(payable(address(wallet)));
        assertEq(address(wallet).balance, 1 ether);
    }
}
