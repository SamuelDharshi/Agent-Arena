// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title EvidenceAnchor
/// @notice Binds a Walrus blob (and the keccak256 of its bytes) to an Arc session, exploit, agent config or
///         decision batch. Records are append-only: a correction adds a record, it never replaces one.
contract EvidenceAnchor {
    enum Kind {
        None,
        Session,
        Exploit,
        Config,
        Decisions
    }

    struct Evidence {
        bytes32 walrusBlobId; // Walrus blob id (u256) as bytes32
        bytes32 contentHash; // keccak256 of the bytes stored in the blob
        uint64 anchoredAt;
    }

    address public immutable admin;
    address public publisher;
    mapping(Kind => mapping(uint256 => Evidence[])) internal _records;

    event EvidenceAnchored(Kind indexed kind, uint256 indexed subjectId, bytes32 blobId, bytes32 contentHash);
    event PublisherSet(address indexed publisher);

    error NotAdmin();
    error NotPublisher();
    error ZeroAddress();
    error EmptyEvidence();

    constructor(address admin_, address publisher_) {
        if (admin_ == address(0) || publisher_ == address(0)) revert ZeroAddress();
        admin = admin_;
        publisher = publisher_;
        emit PublisherSet(publisher_);
    }

    /// @notice Zero disables publishing (fail-closed).
    function setPublisher(address publisher_) external {
        if (msg.sender != admin) revert NotAdmin();
        publisher = publisher_;
        emit PublisherSet(publisher_);
    }

    function anchor(Kind kind, uint256 subjectId, bytes32 blobId, bytes32 contentHash) external {
        if (msg.sender != publisher) revert NotPublisher();
        if (kind == Kind.None || blobId == bytes32(0) || contentHash == bytes32(0)) revert EmptyEvidence();
        _records[kind][subjectId].push(Evidence(blobId, contentHash, uint64(block.timestamp)));
        emit EvidenceAnchored(kind, subjectId, blobId, contentHash);
    }

    function countOf(Kind kind, uint256 subjectId) public view returns (uint256) {
        return _records[kind][subjectId].length;
    }

    function recordAt(Kind kind, uint256 subjectId, uint256 index) external view returns (Evidence memory) {
        return _records[kind][subjectId][index];
    }

    /// @notice Latest record, or an all-zero record when nothing was anchored.
    function latest(Kind kind, uint256 subjectId) external view returns (Evidence memory e) {
        uint256 n = _records[kind][subjectId].length;
        if (n != 0) e = _records[kind][subjectId][n - 1];
    }
}
