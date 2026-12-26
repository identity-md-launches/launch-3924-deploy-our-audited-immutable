// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PSTAccount} from "../src/PSTAccount.sol";
import {PSTRegistry} from "../src/PSTRegistry.sol";

/// @notice Simulation only. No signer and no broadcast. The real launch uses IMD's own factory and salts.
contract Rehearse {
    error WrongChain();

    function run() external returns (PSTAccount implementation, PSTRegistry collection) {
        if (block.chainid != 1) revert WrongChain();
        implementation = new PSTAccount{salt: keccak256("rehearse account")}();
        collection = new PSTRegistry{salt: keccak256("rehearse registry")}(address(implementation));
    }
}
