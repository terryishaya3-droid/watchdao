;; WatchDAO - Decentralized Neighborhood Watch DAO Contract
;; Handles member management, governance, voting, and treasury operations

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MEMBERSHIP_FEE u1000000) ;; 1 STX in microSTX
(define-constant MIN_PROPOSAL_THRESHOLD u100) ;; Minimum tokens to create proposal
(define-constant VOTING_PERIOD u144) ;; ~24 hours in blocks
(define-constant QUORUM_THRESHOLD u20) ;; 20% of total members

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u1001))
(define-constant ERR_ALREADY_MEMBER (err u1002))
(define-constant ERR_NOT_MEMBER (err u1003))
(define-constant ERR_INSUFFICIENT_BALANCE (err u1004))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u1005))
(define-constant ERR_VOTING_ENDED (err u1006))
(define-constant ERR_ALREADY_VOTED (err u1007))
(define-constant ERR_INSUFFICIENT_TOKENS (err u1008))
(define-constant ERR_PROPOSAL_ACTIVE (err u1009))
(define-constant ERR_QUORUM_NOT_MET (err u1010))

;; ===== DATA STRUCTURES =====

;; Member information
(define-map members
    principal
    {
        join-block: uint,
        token-balance: uint,
        reputation-score: uint,
        proposals-created: uint,
        votes-cast: uint,
        is-active: bool
    }
)

;; Proposal structure
(define-map proposals
    uint
    {
        creator: principal,
        title: (string-ascii 100),
        description: (string-ascii 500),
        funding-amount: uint,
        votes-for: uint,
        votes-against: uint,
        voters-count: uint,
        created-at: uint,
        voting-ends-at: uint,
        executed: bool,
        passed: bool
    }
)

;; Track who voted on which proposals
(define-map proposal-votes
    {proposal-id: uint, voter: principal}
    {vote: bool, voting-power: uint}
)

;; ===== STORAGE VARIABLES =====
(define-data-var next-proposal-id uint u1)
(define-data-var total-members uint u0)
(define-data-var total-supply uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var contract-active bool true)

;; ===== PRIVATE FUNCTIONS =====

(define-private (calculate-voting-power (member principal))
    (let (
        (member-data (unwrap! (map-get? members member) u0))
        (token-balance (get token-balance member-data))
        (reputation (get reputation-score member-data))
    )
        (+ token-balance (/ reputation u10)) ;; Voting power = tokens + reputation/10
    )
)

(define-private (is-member (address principal))
    (match (map-get? members address)
        member-data (get is-active member-data)
        false
    )
)

(define-private (update-member-stats (member principal) (field (string-ascii 20)))
    (let (
        (current-data (unwrap! (map-get? members member) false))
    )
        (if (is-eq field "proposals")
            (map-set members member
                (merge current-data {proposals-created: (+ (get proposals-created current-data) u1)})
            )
            (if (is-eq field "votes")
                (map-set members member
                    (merge current-data {votes-cast: (+ (get votes-cast current-data) u1)})
                )
                false
            )
        )
    )
)

;; ===== PUBLIC FUNCTIONS =====

;; Join the DAO by paying membership fee
(define-public (join-dao)
    (let (
        (sender tx-sender)
        (current-balance (stx-get-balance sender))
    )
        (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
        (asserts! (not (is-member sender)) ERR_ALREADY_MEMBER)
        (asserts! (>= current-balance MEMBERSHIP_FEE) ERR_INSUFFICIENT_BALANCE)
        
        ;; Transfer membership fee to contract
        (try! (stx-transfer? MEMBERSHIP_FEE sender (as-contract tx-sender)))
        
        ;; Add member
        (map-set members sender {
            join-block: stacks-block-height,
            token-balance: u100, ;; Initial token allocation
            reputation-score: u10, ;; Starting reputation
            proposals-created: u0,
            votes-cast: u0,
            is-active: true
        })
        
        ;; Update counters
        (var-set total-members (+ (var-get total-members) u1))
        (var-set total-supply (+ (var-get total-supply) u100))
        (var-set treasury-balance (+ (var-get treasury-balance) MEMBERSHIP_FEE))
        
        (ok sender)
    )
)

;; Create a new governance proposal
(define-public (create-proposal (title (string-ascii 100)) (description (string-ascii 500)) (funding-amount uint))
    (let (
        (sender tx-sender)
        (proposal-id (var-get next-proposal-id))
        (member-data (unwrap! (map-get? members sender) ERR_NOT_MEMBER))
    )
        (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
        (asserts! (is-member sender) ERR_NOT_MEMBER)
        (asserts! (>= (get token-balance member-data) MIN_PROPOSAL_THRESHOLD) ERR_INSUFFICIENT_TOKENS)
        
        ;; Create proposal
        (map-set proposals proposal-id {
            creator: sender,
            title: title,
            description: description,
            funding-amount: funding-amount,
            votes-for: u0,
            votes-against: u0,
            voters-count: u0,
            created-at: stacks-block-height,
            voting-ends-at: (+ stacks-block-height VOTING_PERIOD),
            executed: false,
            passed: false
        })
        
        ;; Update stats
        (update-member-stats sender "proposals")
        (var-set next-proposal-id (+ proposal-id u1))
        
        (ok proposal-id)
    )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
    (let (
        (sender tx-sender)
        (proposal-data (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
        (voting-power (calculate-voting-power sender))
        (vote-key {proposal-id: proposal-id, voter: sender})
    )
        (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
        (asserts! (is-member sender) ERR_NOT_MEMBER)
        (asserts! (<= stacks-block-height (get voting-ends-at proposal-data)) ERR_VOTING_ENDED)
        (asserts! (is-none (map-get? proposal-votes vote-key)) ERR_ALREADY_VOTED)
        
        ;; Record vote
        (map-set proposal-votes vote-key {vote: vote, voting-power: voting-power})
        
        ;; Update proposal vote counts
        (map-set proposals proposal-id
            (if vote
                (merge proposal-data {
                    votes-for: (+ (get votes-for proposal-data) voting-power),
                    voters-count: (+ (get voters-count proposal-data) u1)
                })
                (merge proposal-data {
                    votes-against: (+ (get votes-against proposal-data) voting-power),
                    voters-count: (+ (get voters-count proposal-data) u1)
                })
            )
        )
        
        ;; Update member stats
        (update-member-stats sender "votes")
        
        (ok voting-power)
    )
)

;; Execute a proposal after voting period ends
(define-public (execute-proposal (proposal-id uint))
    (let (
        (proposal-data (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
        (total-votes (+ (get votes-for proposal-data) (get votes-against proposal-data)))
        (required-quorum (/ (* (var-get total-members) QUORUM_THRESHOLD) u100))
        (passed (and 
            (> (get votes-for proposal-data) (get votes-against proposal-data))
            (>= (get voters-count proposal-data) required-quorum)
        ))
    )
        (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
        (asserts! (> stacks-block-height (get voting-ends-at proposal-data)) ERR_PROPOSAL_ACTIVE)
        (asserts! (not (get executed proposal-data)) ERR_NOT_AUTHORIZED)
        (asserts! (>= (get voters-count proposal-data) required-quorum) ERR_QUORUM_NOT_MET)
        
        ;; Mark as executed
        (map-set proposals proposal-id
            (merge proposal-data {executed: true, passed: passed})
        )
        
        ;; If passed and requires funding, transfer from treasury
        (if (and passed (> (get funding-amount proposal-data) u0))
            (begin
                (asserts! (>= (var-get treasury-balance) (get funding-amount proposal-data)) ERR_INSUFFICIENT_BALANCE)
                (try! (as-contract (stx-transfer? (get funding-amount proposal-data) tx-sender (get creator proposal-data))))
                (var-set treasury-balance (- (var-get treasury-balance) (get funding-amount proposal-data)))
                (ok {executed: true, passed: true, funded: (get funding-amount proposal-data)})
            )
            (ok {executed: true, passed: passed, funded: u0})
        )
    )
)

;; Distribute tokens to members for participation
(define-public (distribute-rewards (recipient principal) (amount uint))
    (let (
        (sender tx-sender)
        (member-data (unwrap! (map-get? members recipient) ERR_NOT_MEMBER))
    )
        (asserts! (or (is-eq sender CONTRACT_OWNER) (is-eq sender (as-contract tx-sender))) ERR_NOT_AUTHORIZED)
        (asserts! (is-member recipient) ERR_NOT_MEMBER)
        
        ;; Update recipient balance
        (map-set members recipient
            (merge member-data {
                token-balance: (+ (get token-balance member-data) amount),
                reputation-score: (+ (get reputation-score member-data) (/ amount u10))
            })
        )
        
        ;; Update total supply
        (var-set total-supply (+ (var-get total-supply) amount))
        
        (ok amount)
    )
)

;; ===== READ-ONLY FUNCTIONS =====

(define-read-only (get-member-info (member principal))
    (map-get? members member)
)

(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals proposal-id)
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
    (map-get? proposal-votes {proposal-id: proposal-id, voter: voter})
)

(define-read-only (get-member-voting-power (member principal))
    (calculate-voting-power member)
)

(define-read-only (get-dao-stats)
    {
        total-members: (var-get total-members),
        total-supply: (var-get total-supply),
        treasury-balance: (var-get treasury-balance),
        next-proposal-id: (var-get next-proposal-id),
        contract-active: (var-get contract-active)
    }
)

(define-read-only (is-proposal-active (proposal-id uint))
    (match (map-get? proposals proposal-id)
        proposal-data (and 
            (<= stacks-block-height (get voting-ends-at proposal-data))
            (not (get executed proposal-data))
        )
        false
    )
)

(define-read-only (get-contract-balance)
    (stx-get-balance (as-contract tx-sender))
)

;; title: watch-dao
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

