// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

/// @dev Original deterministic vector studies. The SVG takes only internal
/// labels, decimal numbers and status. User fields enter the JSON once.
library TileCard {
    using Strings for uint256;

    function _piece(uint8 family, uint256 id) private pure returns (string memory label, string memory path) {
        if (family == 0) return ("Penrose kite", "M0 -120L-141 74L0 120L141 74Z");
        if (family == 1) return ("Penrose dart", "M0 -100L-145 100L0 53L145 100Z");
        if (family == 2) return ("Pinwheel", "M-150 75L150 75L-150 -75Z");
        if (family == 3) {
            return
                ("ein-monotile Hat", "M75 22L150 65L125 108H25L0 65L-75 108L-150 65L-125 22H-75V-65L0 -108L25 -65H75Z");
        }
        if (family == 4) {
            return ("Loop-tile", "M-127 0L-63 -110H64L128 0L64 110H-63ZM-64 0L-32 55H32L64 0L32 -55H-32Z");
        }
        uint256 word = (id - 1) % 23 + 2;
        label = string.concat(word < 10 ? "eintile-0" : "eintile-", word.toString());
        for (uint256 i; i < 5; ++i) {
            string memory glyph = (word & (16 >> i)) == 0 ? " -45l44 22v90l-44 -22Z" : " -95l44 22v140l-44 -22Z";
            path = string.concat(path, "M", (i * 60 + 8).toString(), glyph);
        }
    }

    function geometryHash(uint8 family, uint256 id) internal pure returns (bytes32) {
        (string memory label, string memory path) = _piece(family, id);
        return keccak256(abi.encode(family, label, path));
    }

    function _svg(uint8 family, string memory serial, string memory label, string memory path, string memory status)
        private
        pure
        returns (string memory)
    {
        string memory base = string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 520 600" font-family="monospace" fill="#fcf6e4">',
            '<rect width="520" height="600" fill="#0e1d29"/>',
            '<path stroke="#495760" d="M32 80H488M32 510H488M260 95V495M60 295H460"/>',
            '<g fill="none" stroke="#506374" stroke-dasharray="2 8">',
            '<circle cx="260" cy="295" r="178"/><circle cx="260" cy="295" r="105"/></g>',
            '<text x="32" y="56" font-size="32">P$T*</text>',
            '<text x="488" y="54" font-size="21" text-anchor="end">NO. ',
            serial,
            "</text>"
        );
        return string.concat(
            base,
            '<g transform="translate(',
            family == 5 ? "110" : "260",
            ' 295)" stroke-linejoin="round" stroke-width="3">',
            '<path transform="translate(0 12)" fill-rule="evenodd" stroke="#99ebc9" fill="#246865" d="',
            path,
            '"/><path stroke="#fcf6e4" fill="#99ebc9" fill-rule="evenodd" d="',
            path,
            '"/></g>',
            '<text x="32" y="552" font-size="26">',
            label,
            "</text>",
            '<text x="32" y="579" font-size="16" fill="#99ebc9">',
            status,
            '</text><text x="488" y="553" font-size="19" text-anchor="end">$PLACE 1</text></svg>'
        );
    }

    function _address(address value) private pure returns (string memory) {
        return value == address(0) ? "null" : string.concat('"', Strings.toHexString(value), '"');
    }

    function render(uint256 id, uint8 family, address holder, address tba, string memory did, string memory pointer)
        internal
        pure
        returns (string memory)
    {
        (string memory label, string memory path) = _piece(family, id);
        string memory serial = id.toString();
        string memory phase = tba == address(0) ? "UNBOUND" : "BOUND";
        string memory svg = _svg(family, serial, label, path, holder == address(0) ? "CONTROL UNAVAILABLE" : phase);
        string memory identity = string.concat(
            'data:application/json;utf8,{"name":"Personal Superposition Token ',
            serial,
            '","tile_id":',
            serial,
            ',"layingOrder":',
            serial,
            ',"tileFamily":',
            uint256(family).toString(),
            ',"words":"',
            label,
            '","place_value":1,"state":"',
            phase,
            '"'
        );
        string memory binding = _binding(holder, tba, did, pointer);
        return string.concat(identity, binding, ',"image":"data:image/svg+xml;base64,', Base64.encode(bytes(svg)), '"}');
    }

    function _binding(address holder, address tba, string memory did, string memory pointer)
        private
        pure
        returns (string memory)
    {
        return string.concat(
            ',"holder_address":',
            _address(holder),
            ',"bound_key":',
            _address(tba),
            ',"atDid":"',
            did,
            '","einPointer":"',
            pointer,
            '","controlUnavailable":',
            holder == address(0) ? "true" : "false"
        );
    }
}
