// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Rehearse, PSTRegistry, PSTAccount} from "../script/Rehearse.s.sol";
import {Test} from "forge-std/Test.sol";

contract DeploymentTest is Test {
    /// @dev Compiled independently from 2a76137807897ae00332a0afd594192c536edde9.
    /// The registry's address argument is appended by the factory after this code.
    function testCreationCodeMatchesPinnedBuild() public pure {
        assertEq(
            keccak256(type(PSTAccount).creationCode), 0x0d87d3f2982c3acd8781c2d0a88c4fce3cab577d1bd8cf0a448a0ecbf7713e30
        );
        assertEq(
            keccak256(type(PSTRegistry).creationCode),
            0x0b92566b86be48d6a232434ed1e84c602155d611471bab746cb3e64ee9ee7eca
        );
    }

    function testPrefundingThePredictedRegistryDoesNotCreateACredit() public {
        vm.chainId(1);
        Rehearse rehearsal = new Rehearse();
        address predictedAccount = vm.computeCreate2Address(
            keccak256("rehearse account"), keccak256(type(PSTAccount).creationCode), address(rehearsal)
        );
        bytes memory init = bytes.concat(type(PSTRegistry).creationCode, abi.encode(predictedAccount));
        address predicted =
            vm.computeCreate2Address(keccak256("rehearse registry"), keccak256(init), address(rehearsal));
        assertEq(predicted.code.length, 0);
        (bool funded,) = predicted.call{value: 1 wei}("");
        assertTrue(funded);
        uint256 openingBalance = predicted.balance;
        (PSTAccount implementation, PSTRegistry collection) = rehearsal.run();
        assertEq(address(implementation), predictedAccount);
        assertEq(address(collection), predicted);
        address treasury = collection.treasury();
        assertEq(collection.pendingWithdrawals(treasury), 0);
        vm.prank(treasury);
        vm.expectRevert(PSTRegistry.NothingToWithdraw.selector);
        collection.withdraw();

        address buyer = makeAddr("prefunding test buyer");
        vm.deal(buyer, 0.005 ether);
        vm.prank(buyer);
        collection.mint{value: 0.005 ether}(0);
        assertEq(collection.pendingWithdrawals(treasury), 0.005 ether);
        uint256 before = treasury.balance;
        vm.prank(treasury);
        collection.withdraw();
        assertEq(treasury.balance, before + 0.005 ether);
        assertEq(predicted.balance, openingBalance);
        assertEq(collection.pendingWithdrawals(treasury), 0);
    }

    function testMainnetDeploymentInOneCallAndRuntimePolicy() public {
        Rehearse rehearsal = new Rehearse();
        vm.chainId(11_155_111);
        vm.expectRevert(Rehearse.WrongChain.selector);
        rehearsal.run();
        vm.chainId(1);
        (PSTAccount implementation, PSTRegistry collection) = rehearsal.run();
        assertEq(collection.accountImplementation(), address(implementation));
        assertEq(implementation.owner(), address(0));
        assertEq(collection.totalMinted(), 0);
        assertEq(collection.treasury(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertLe(type(PSTAccount).creationCode.length, 49_152);
        assertLe(type(PSTRegistry).creationCode.length + 32, 49_152);
        inspectRuntime(address(collection).code);
        inspectRuntime(address(implementation).code);
    }

    function inspectRuntime(bytes memory code) private pure {
        assertGt(code.length, 0);
        assertLe(code.length, 24_576);
        bool reachable = true;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                i += op - 0x5f;
            } else if (reachable) {
                require(op != 0xf4 && op != 0xf2 && op != 0xff, "forbidden runtime opcode");
                if (op == 0 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe) reachable = false;
            }
        }
    }
}
