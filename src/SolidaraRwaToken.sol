// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

/// @notice What the token tells its payouts module before any balance changes.
interface IBalanceHook {
    enum Kind { Transfer, Mint, Burn, Recovery }
    function onBalanceChange(address from, uint256 fromBalance, address to, uint256 toBalance, uint256 amount, Kind kind) external;
}

/// @title SolidaraRwaToken
/// @notice A minimal permissioned security token in the ERC-3643 spirit, for the Arc testnet slice:
///         only verified, unfrozen wallets can hold or move it, an agent mints, burns, freezes and recovers lost
///         wallets, and every balance change is announced first to the payouts module so distributions stay exact.
contract SolidaraRwaToken is ERC20, AccessControl {
    bytes32 public constant AGENT_ROLE = keccak256("AGENT_ROLE");

    mapping(address => bool) public isVerified;
    mapping(address => bool) public isFrozen;
    IBalanceHook public payouts;
    bool private _recovering;

    error NotVerified(address account);
    error Frozen(address account);
    error ZeroAddress();
    error SameWallet();

    event IdentitySet(address indexed account, bool verified);
    event FrozenSet(address indexed account, bool frozen);
    event Recovered(address indexed lost, address indexed replacement, uint256 amount);
    event PayoutsSet(address payouts);

    constructor(string memory name_, string memory symbol_, address admin, address agent) ERC20(name_, symbol_) {
        if (admin == address(0) || agent == address(0)) revert ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(AGENT_ROLE, agent);
    }

    /// @notice The module that shares payouts. It must see every balance from the first mint, so it is set before any.
    function setPayouts(IBalanceHook module) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(totalSupply() == 0, "set before minting");
        payouts = module;
        emit PayoutsSet(address(module));
    }

    function setVerified(address account, bool verified) external onlyRole(AGENT_ROLE) {
        isVerified[account] = verified;
        emit IdentitySet(account, verified);
    }

    function setFrozen(address account, bool frozen) external onlyRole(AGENT_ROLE) {
        isFrozen[account] = frozen;
        emit FrozenSet(account, frozen);
    }

    function mint(address to, uint256 amount) external onlyRole(AGENT_ROLE) {
        _mint(to, amount);
    }

    function burn(address from, uint256 amount) external onlyRole(AGENT_ROLE) {
        _burn(from, amount);
    }

    /// @notice Lost wallet → the same investor's new, verified wallet. Tokens and unpaid payouts move together.
    function recover(address lost, address replacement) external onlyRole(AGENT_ROLE) {
        if (lost == replacement) revert SameWallet();
        if (isFrozen[replacement]) revert Frozen(replacement);
        // As in ERC-3643: a frozen wallet's freeze follows its tokens, so recovery can't launder a sanctioned holder.
        if (isFrozen[lost]) {
            isFrozen[replacement] = true;
            emit FrozenSet(replacement, true);
        }
        uint256 bal = balanceOf(lost);
        _recovering = true;
        _transfer(lost, replacement, bal);
        _recovering = false;
        emit Recovered(lost, replacement, bal);
    }

    function _update(address from, address to, uint256 value) internal override {
        bool mintOrBurn = from == address(0) || to == address(0);
        if (!mintOrBurn && !_recovering) {
            if (isFrozen[from]) revert Frozen(from);
            if (isFrozen[to]) revert Frozen(to);
        }
        if (to != address(0) && !isVerified[to]) revert NotVerified(to);
        if (from == address(0) && isFrozen[to]) revert Frozen(to);
        if (address(payouts) != address(0)) {
            IBalanceHook.Kind kind = from == address(0)
                ? IBalanceHook.Kind.Mint
                : to == address(0) ? IBalanceHook.Kind.Burn : _recovering ? IBalanceHook.Kind.Recovery : IBalanceHook.Kind.Transfer;
            payouts.onBalanceChange(from, from == address(0) ? 0 : balanceOf(from), to, to == address(0) ? 0 : balanceOf(to), value, kind);
        }
        super._update(from, to, value);
    }
}
