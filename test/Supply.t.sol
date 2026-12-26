// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import {Fixture, PSTRegistry} from "./Fixture.sol";

contract ManyMints {
    function buy(PSTRegistry registry) external payable {
        for (uint256 i; i < 100; ++i) {
            registry.mint{value: 0.005 ether}(i == 99 ? 5 : 0);
        }
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return 0x150b7a02;
    }
}

contract FullCountTest is Fixture {
    ManyMints internal buyer;

    // Two phases, with the bulk purchases left out of the gas count: each mint also writes the tile's
    // eight account addresses, so 5,000 of them no longer fit in one call's default limit.
    function setUp() public override {
        super.setUp();
        buyer = new ManyMints();
        buyHalf();
    }

    function buyHalf() private {
        vm.pauseGasMetering();
        for (uint256 i; i < 50; ++i) {
            buyer.buy{value: 0.5 ether}(registry);
        }
        vm.resumeGasMetering();
    }

    function testAllMints() public {
        buyHalf();
        assertEq(registry.totalSupply(), 10000);
        assertEq(registry.pendingWithdrawals(TREASURY), 50 ether);
        address wallet = registry.createAccount(10_000, 0);
        vm.prank(address(buyer));
        registry.collapse(
            10_000, wallet, string.concat("did:plc:", repeat("x", 120)), string.concat("ein:", repeat("y", 252))
        );
        vm.cool(address(registry));
        uint256 start = gasleft();
        string memory json = registry.tokenURI{gas: 16_769_999}(10_000);
        uint256 spent = start - gasleft();
        emit log_named_uint("Five digit word tile with maximum fields", spent);
        assertLt(spent, 16_770_000);
        assertGt(bytes(json).length, 0);
        vm.prank(address(buyer));
        registry.exit(5000);
        assertTrue(registry.controlUnavailable(5000));
        assertTrue(registry.stateOf(5000) == PSTRegistry.Phase.UNBOUND);
        assertEq(registry.totalMinted(), 10_000);
        assertEq(registry.totalSupply(), 9_999);
        assertEq(registry.tile(10_000).layingOrder, 10_000);
        vm.expectRevert(PSTRegistry.SoldOut.selector);
        registry.mint{value: FEE}(3);
    }
}
