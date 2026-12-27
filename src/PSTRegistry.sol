// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC6551Registry, IPSTControl, TokenBound} from "./TokenBound.sol";
import {TileCard} from "./TileCard.sol";

/// @notice Personal Superposition Tokens. A tile is permanent, its current control is not.
/// History indices start at zero. Binding version zero means UNBOUND.
contract PSTRegistry is ERC721, IPSTControl {
    enum Phase {
        UNBOUND,
        BOUND
    }
    enum Change {
        Mint,
        Transfer,
        Collapse,
        DID,
        Pointer,
        Account,
        Exit
    }

    struct Tile {
        uint256 tileId;
        uint256 layingOrder;
        uint8 tileFamily;
        bytes32 geometryHash;
    }

    struct Binding {
        address tbaAccount;
        bytes32 salt;
        uint256 chainId;
        string atDid;
        string einPointer;
    }

    struct Transition {
        Change kind;
        address actor;
        address from;
        address to;
        uint256 bindingVersion;
    }

    error InvalidFamily();
    error IncorrectFee();
    error SoldOut();
    error NotHolder();
    error AlreadyBound();
    error Unbound();
    error InvalidDID();
    error InvalidPointer();
    error InvalidAccount();
    error RegistryUnavailable();
    error OwnershipCycle();
    error Unchanged();
    error NothingToWithdraw();
    error PaymentFailed();
    error AccountHoldsTile();

    event TileLaid(uint256 indexed tokenId, uint8 tileFamily, uint256 layingOrder, bytes32 geometryHash);
    event Collapsed(
        uint256 indexed tokenId, address indexed holder, address indexed tbaAccount, string atDid, string einPointer
    );
    event BindingRecorded(
        uint256 indexed tokenId,
        uint256 indexed version,
        address indexed account,
        bytes32 salt,
        string atDid,
        string einPointer
    );
    event TransitionRecorded(
        uint256 indexed tokenId,
        uint256 indexed revision,
        Change kind,
        address actor,
        address from,
        address to,
        uint256 bindingVersion
    );
    event ControlUnavailable(uint256 indexed tokenId, address indexed lastOwner);
    event Withdrawal(address indexed recipient, uint256 amount);
    event MetadataUpdate(uint256 tokenId);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);

    uint256 public constant MAX_SUPPLY = 10_000;
    uint256 public constant PLACE_VALUE = 1;
    uint256 public constant MINT_FEE = 0.005 ether;
    uint256 public constant ROYALTY_BPS = 200;
    uint256 public constant MAX_DID_LENGTH = 128;
    uint256 public constant MAX_POINTER_LENGTH = 256;
    uint256 public constant ACCOUNT_SLOTS = 8;
    address public constant treasury = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address public constant ERC6551_REGISTRY = TokenBound.REGISTRY;
    address public immutable accountImplementation;

    uint256 public totalMinted;
    uint256 public totalSupply;
    mapping(address => uint256) public pendingWithdrawals;
    /// @notice The minted tile whose supported account (salt 0 through 7) lives at this address, deployed
    /// or not. Zero for every other address. Written once at mint and kept after exit.
    mapping(address => uint256) public tileOfAccount;
    mapping(uint256 => bool) public controlUnavailable;
    mapping(uint256 => Tile) private _tiles;
    mapping(uint256 => Binding[]) private _bindings;
    mapping(uint256 => Transition[]) private _history;

    constructor(address implementation) ERC721("Personal Superposition Token", "PST") {
        if (implementation == address(0)) revert InvalidAccount();
        accountImplementation = implementation;
    }

    modifier onlyHolder(uint256 tokenId) {
        if (msg.sender != ownerOf(tokenId)) revert NotHolder();
        _;
    }

    function supportsInterface(bytes4 interfaceId) public view override returns (bool) {
        return interfaceId == 0x2a55205a || interfaceId == 0x49064906 || super.supportsInterface(interfaceId);
    }

    function royaltyInfo(uint256, uint256 salePrice) external pure returns (address, uint256) {
        // The exact 2% fraction reduces to 1/50. Safe even for uint256.max.
        return (treasury, salePrice / (10_000 / ROYALTY_BPS));
    }

    function mint(uint8 tileFamily) external payable returns (uint256 tokenId) {
        if (tileFamily > 5) revert InvalidFamily();
        if (msg.value != MINT_FEE) revert IncorrectFee();
        if (totalMinted == MAX_SUPPLY) revert SoldOut();
        tokenId = ++totalMinted;
        ++totalSupply;
        pendingWithdrawals[treasury] += msg.value;
        bytes32 geometry = TileCard.geometryHash(tileFamily, tokenId);
        _tiles[tokenId] = Tile(tokenId, tokenId, tileFamily, geometry);
        emit TileLaid(tokenId, tileFamily, tokenId, geometry);
        // CREATE2 cannot be inverted at transfer time, so each tile's account addresses are listed here.
        for (uint256 i; i < ACCOUNT_SLOTS; ++i) {
            tileOfAccount[TokenBound.predict(accountImplementation, bytes32(i), tokenId)] = tokenId;
        }
        _safeMint(msg.sender, tokenId);
    }

    function withdraw() external {
        uint256 amount = pendingWithdrawals[msg.sender];
        if (amount == 0) revert NothingToWithdraw();
        pendingWithdrawals[msg.sender] = 0;
        emit Withdrawal(msg.sender, amount);
        (bool ok,) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert PaymentFailed();
    }

    /// @notice Predict a canonical on-chain account even before minting.
    function account(uint256 tokenId, bytes32 salt) public view returns (address) {
        if (uint256(salt) >= ACCOUNT_SLOTS || tokenId == 0 || tokenId > MAX_SUPPLY) revert InvalidAccount();
        return TokenBound.predict(accountImplementation, salt, tokenId);
    }

    /// @notice Permissionless and idempotent. Only collapse or updateAccount confers control.
    function createAccount(uint256 tokenId, bytes32 salt) external returns (address) {
        _requireOwned(tokenId);
        address expected = account(tokenId, salt);
        if (ERC6551_REGISTRY.codehash != TokenBound.REGISTRY_HASH || accountImplementation.code.length == 0) {
            revert RegistryUnavailable();
        }
        address created = IERC6551Registry(ERC6551_REGISTRY)
            .createAccount(accountImplementation, salt, block.chainid, address(this), tokenId);
        if (created != expected) revert InvalidAccount();
        return created;
    }

    function _authenticate(uint256 tokenId, address candidate) private view returns (bytes32 salt) {
        if (candidate == msg.sender) revert OwnershipCycle();
        salt = TokenBound.saltOf(candidate);
        if (
            candidate != account(tokenId, salt) || accountImplementation.code.length == 0
                || candidate.codehash != keccak256(TokenBound.runtime(accountImplementation, salt, tokenId))
        ) {
            revert InvalidAccount();
        }
    }

    function collapse(uint256 tokenId, address tbaAccount, string calldata atDid, string calldata einPointer)
        external
        onlyHolder(tokenId)
    {
        if (_bindings[tokenId].length != 0) revert AlreadyBound();
        _validateDID(atDid);
        _validatePointer(einPointer);
        bytes32 salt = _authenticate(tokenId, tbaAccount);
        emit Collapsed(tokenId, msg.sender, tbaAccount, atDid, einPointer);
        _recordBinding(tokenId, Change.Collapse, Binding(tbaAccount, salt, block.chainid, atDid, einPointer));
    }

    function updateDID(uint256 tokenId, string calldata atDid) external onlyHolder(tokenId) {
        Binding memory next = bindingOf(tokenId);
        _validateDID(atDid);
        if (keccak256(bytes(next.atDid)) == keccak256(bytes(atDid))) revert Unchanged();
        next.atDid = atDid;
        _recordBinding(tokenId, Change.DID, next);
    }

    function updateEinPointer(uint256 tokenId, string calldata einPointer) external onlyHolder(tokenId) {
        Binding memory next = bindingOf(tokenId);
        _validatePointer(einPointer);
        if (keccak256(bytes(next.einPointer)) == keccak256(bytes(einPointer))) revert Unchanged();
        next.einPointer = einPointer;
        _recordBinding(tokenId, Change.Pointer, next);
    }

    function updateAccount(uint256 tokenId, address tbaAccount) external onlyHolder(tokenId) {
        Binding memory next = bindingOf(tokenId);
        if (next.tbaAccount == tbaAccount) revert Unchanged();
        next.salt = _authenticate(tokenId, tbaAccount);
        next.tbaAccount = tbaAccount;
        next.chainId = block.chainid;
        _recordBinding(tokenId, Change.Account, next);
    }

    function _recordBinding(uint256 tokenId, Change kind, Binding memory next) private {
        _bindings[tokenId].push(next);
        emit BindingRecorded(
            tokenId, _bindings[tokenId].length, next.tbaAccount, next.salt, next.atDid, next.einPointer
        );
        _record(tokenId, kind, msg.sender, msg.sender);
        emit MetadataUpdate(tokenId);
    }

    function _validateDID(string calldata value) private pure {
        bytes calldata data = bytes(value);
        if (
            data.length <= 8 || data.length > MAX_DID_LENGTH
                || (bytes8(data[:8]) != "did:plc:" && bytes8(data[:8]) != "did:web:") || !_safe(data, 8, false)
        ) revert InvalidDID();
    }

    function _validatePointer(string calldata value) private pure {
        bytes calldata data = bytes(value);
        if (data.length <= 4 || data.length > MAX_POINTER_LENGTH || bytes4(data[:4]) != "ein:" || !_safe(data, 4, true))
        {
            revert InvalidPointer();
        }
    }

    function _safe(bytes calldata data, uint256 start, bool pointer) private pure returns (bool) {
        bool hasIdentifier = false;
        for (uint256 i = start; i < data.length; ++i) {
            bytes1 c = data[i];
            if ((c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9")) {
                hasIdentifier = true;
            } else if (
                c != "-" && c != "_" && c != "." && c != ":"
                    && !(pointer && (c == "/" || c == "~" || c == "@" || c == "?" || c == "=" || c == "&" || c == "+"))
            ) {
                return false;
            }
        }
        return hasIdentifier;
    }

    function burn(uint256 tokenId) public onlyHolder(tokenId) {
        // A tile held by one of this tile's accounts can only leave through that account, and exit
        // disables it for good. Nothing can enter these accounts after this tile was minted.
        for (uint256 i; i < ACCOUNT_SLOTS; ++i) {
            if (balanceOf(TokenBound.predict(accountImplementation, bytes32(i), tokenId)) != 0) {
                revert AccountHoldsTile();
            }
        }
        _burn(tokenId);
    }

    function exit(uint256 tokenId) external {
        burn(tokenId);
    }

    /// @dev All mint, transfer and burn paths use this same hook, before any receiver callback.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        if (to != address(0)) {
            uint256 versions = _bindings[tokenId].length;
            if (versions != 0 && to == _bindings[tokenId][versions - 1].tbaAccount) revert OwnershipCycle();
            if (
                to == address(this) || to == accountImplementation || to == ERC6551_REGISTRY || TokenBound.isAccount(to)
            ) {
                revert OwnershipCycle();
            }
            // A transfer to an empty address could precede CREATE2. The eight supported accounts of
            // every minted tile, this one included, are refused whether deployed or not, so no chain of
            // tiles can close through them. An account of a tile not yet minted, or one made with
            // another salt or implementation, is not recognisable until it has code.
            if (tileOfAccount[to] != 0) revert OwnershipCycle();
        }

        from = super._update(to, tokenId, auth);
        if (from == address(0)) {
            _record(tokenId, Change.Mint, from, to);
        } else if (to == address(0)) {
            --totalSupply;
            controlUnavailable[tokenId] = true;
            _record(tokenId, Change.Exit, from, to);
            emit ControlUnavailable(tokenId, from);
        } else {
            _record(tokenId, Change.Transfer, from, to);
            emit MetadataUpdate(tokenId);
        }
    }

    function _record(uint256 id, Change kind, address from, address to) private {
        uint256 version = _bindings[id].length;
        _history[id].push(Transition(kind, msg.sender, from, to, version));
        emit TransitionRecorded(id, _history[id].length, kind, msg.sender, from, to, version);
    }

    /// @notice Same owner source as ERC-721 ownerOf. A dead or unknown tile returns no controller.
    function control(uint256 id) public view returns (address holder, address active, uint256 revision) {
        holder = _ownerOf(id);
        uint256 n = _bindings[id].length;
        if (holder != address(0) && n != 0) active = _bindings[id][n - 1].tbaAccount;
        revision = _history[id].length;
    }

    function tile(uint256 tokenId) public view returns (Tile memory) {
        if (tokenId == 0 || tokenId > totalMinted) revert ERC721NonexistentToken(tokenId);
        return _tiles[tokenId];
    }

    function stateOf(uint256 tokenId) external view returns (Phase) {
        tile(tokenId);
        return _bindings[tokenId].length == 0 ? Phase.UNBOUND : Phase.BOUND;
    }

    function bindingOf(uint256 tokenId) public view returns (Binding memory) {
        uint256 n = _bindings[tokenId].length;
        if (n == 0) revert Unbound();
        return _bindings[tokenId][n - 1];
    }

    function bindingCount(uint256 tokenId) external view returns (uint256) {
        return _bindings[tokenId].length;
    }

    function bindingAt(uint256 tokenId, uint256 index) external view returns (Binding memory) {
        return _bindings[tokenId][index];
    }

    function transitionCount(uint256 tokenId) external view returns (uint256) {
        return _history[tokenId].length;
    }

    function transitionAt(uint256 tokenId, uint256 index) external view returns (Transition memory) {
        return _history[tokenId][index];
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        return tileURI(tokenId);
    }

    /// @notice The archive remains readable after exit, independent of live ERC-721 ownership.
    function tileURI(uint256 tokenId) public view returns (string memory) {
        Tile memory piece = tile(tokenId);
        Binding memory current = Binding(address(0), bytes32(0), 0, "", "");
        if (_bindings[tokenId].length != 0) current = bindingOf(tokenId);
        return TileCard.render(
            piece.tileId, piece.tileFamily, _ownerOf(tokenId), current.tbaAccount, current.atDid, current.einPointer
        );
    }
}
