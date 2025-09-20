;; DAO Governance Contract
;; Implements democratic voting mechanisms, member management, and proposal execution
;; Manages member registration, stakes, rewards, and penalties

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_INVALID_AMOUNT (err u201))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u202))
(define-constant ERR_VOTING_CLOSED (err u203))
(define-constant ERR_ALREADY_VOTED (err u204))
(define-constant ERR_NOT_MEMBER (err u205))
(define-constant ERR_ALREADY_MEMBER (err u206))
(define-constant ERR_INSUFFICIENT_STAKE (err u207))
(define-constant ERR_PROPOSAL_EXECUTED (err u208))
(define-constant ERR_VOTING_PERIOD_ACTIVE (err u209))

;; Proposal type constants
(define-constant PROPOSAL_TYPE_FUNDING u1)
(define-constant PROPOSAL_TYPE_PARAMETER u2)
(define-constant PROPOSAL_TYPE_MEMBERSHIP u3)
(define-constant PROPOSAL_TYPE_EMERGENCY u4)

;; Proposal status constants
(define-constant PROPOSAL_STATUS_ACTIVE u1)
(define-constant PROPOSAL_STATUS_PASSED u2)
(define-constant PROPOSAL_STATUS_FAILED u3)
(define-constant PROPOSAL_STATUS_EXECUTED u4)

;; Voting parameters
(define-constant MIN_STAKE_AMOUNT u1000000) ;; 1 STX minimum stake
(define-constant VOTING_PERIOD u1008) ;; ~7 days in blocks
(define-constant QUORUM_THRESHOLD u30) ;; 30% participation required
(define-constant PASS_THRESHOLD u51) ;; 51% approval required

;; Data Maps and Variables

;; Track DAO members
(define-map members
  { member: principal }
  {
    stake-amount: uint,
    voting-power: uint,
    join-date: uint,
    reputation-score: uint,
    proposals-created: uint,
    votes-cast: uint,
    last-activity: uint,
    is-active: bool
  }
)

;; Track proposals
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 128),
    description: (string-ascii 512),
    proposal-type: uint,
    target-contract: (optional principal),
    function-name: (optional (string-ascii 64)),
    parameters: (optional (string-ascii 256)),
    voting-end-height: uint,
    yes-votes: uint,
    no-votes: uint,
    total-votes: uint,
    status: uint,
    execution-delay: uint,
    created-at: uint,
    executed-at: (optional uint)
  }
)

;; Track individual votes
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool, ;; true for yes, false for no
    voting-power: uint,
    timestamp: uint
  }
)

;; Track member rewards
(define-map member-rewards
  { member: principal }
  {
    total-earned: uint,
    last-claimed: uint,
    pending-rewards: uint
  }
)

;; Contract state variables
(define-data-var total-members uint u0)
(define-data-var total-stake uint u0)
(define-data-var next-proposal-id uint u1)
(define-data-var treasury-balance uint u0)
(define-data-var reward-pool uint u0)

;; Private Functions

;; Calculate voting power based on stake and reputation
(define-private (calculate-voting-power (stake uint) (reputation uint))
  (let (
    (base-power (/ stake u1000000)) ;; 1 vote per STX
    (reputation-bonus (/ (* base-power reputation) u1000)) ;; Reputation multiplier
  )
    (+ base-power reputation-bonus)
  )
)

;; Calculate quorum requirement
(define-private (calculate-quorum-requirement)
  (/ (* (var-get total-stake) QUORUM_THRESHOLD) u100)
)

;; Check if proposal passed
(define-private (proposal-passed? (yes-votes uint) (total-votes uint))
  (let (
    (yes-percentage (if (> total-votes u0) (/ (* yes-votes u100) total-votes) u0))
  )
    (>= yes-percentage PASS_THRESHOLD)
  )
)

;; Validate proposal parameters
(define-private (validate-proposal (title (string-ascii 128)) (description (string-ascii 512)) (proposal-type uint))
  (and
    (> (len title) u0)
    (> (len description) u0)
    (and (>= proposal-type u1) (<= proposal-type u4))
  )
)

;; Public Functions

;; Join DAO as member with stake
(define-public (join-dao (stake-amount uint))
  (let (
    (member tx-sender)
    (voting-power (calculate-voting-power stake-amount u1000)) ;; Default reputation
  )
    (asserts! (is-none (map-get? members { member: member })) ERR_ALREADY_MEMBER)
    (asserts! (>= stake-amount MIN_STAKE_AMOUNT) ERR_INSUFFICIENT_STAKE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount member (as-contract tx-sender)))
    
    ;; Register member
    (map-set members
      { member: member }
      {
        stake-amount: stake-amount,
        voting-power: voting-power,
        join-date: stacks-block-height,
        reputation-score: u1000, ;; Default reputation
        proposals-created: u0,
        votes-cast: u0,
        last-activity: stacks-block-height,
        is-active: true
      }
    )
    
    ;; Initialize rewards tracking
    (map-set member-rewards
      { member: member }
      {
        total-earned: u0,
        last-claimed: stacks-block-height,
        pending-rewards: u0
      }
    )
    
    ;; Update contract state
    (var-set total-members (+ (var-get total-members) u1))
    (var-set total-stake (+ (var-get total-stake) stake-amount))
    
    (ok true)
  )
)

;; Increase member stake
(define-public (increase-stake (additional-stake uint))
  (let (
    (member tx-sender)
    (member-data (unwrap! (map-get? members { member: member }) ERR_NOT_MEMBER))
    (current-stake (get stake-amount member-data))
    (new-stake (+ current-stake additional-stake))
    (reputation (get reputation-score member-data))
    (new-voting-power (calculate-voting-power new-stake reputation))
  )
    (asserts! (> additional-stake u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer additional stake
    (try! (stx-transfer? additional-stake member (as-contract tx-sender)))
    
    ;; Update member record
    (map-set members
      { member: member }
      (merge member-data {
        stake-amount: new-stake,
        voting-power: new-voting-power,
        last-activity: stacks-block-height
      })
    )
    
    ;; Update total stake
    (var-set total-stake (+ (var-get total-stake) additional-stake))
    
    (ok new-stake)
  )
)

;; Create new proposal
(define-public (create-proposal 
  (title (string-ascii 128))
  (description (string-ascii 512))
  (proposal-type uint)
  (target-contract (optional principal))
  (function-name (optional (string-ascii 64)))
  (parameters (optional (string-ascii 256)))
  (execution-delay uint))
  (let (
    (proposer tx-sender)
    (proposal-id (var-get next-proposal-id))
    (member-data (unwrap! (map-get? members { member: proposer }) ERR_NOT_MEMBER))
    (voting-end (+ stacks-block-height VOTING_PERIOD))
  )
    (asserts! (validate-proposal title description proposal-type) ERR_INVALID_AMOUNT)
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    
    ;; Create proposal
    (map-set proposals
      { proposal-id: proposal-id }
      {
        proposer: proposer,
        title: title,
        description: description,
        proposal-type: proposal-type,
        target-contract: target-contract,
        function-name: function-name,
        parameters: parameters,
        voting-end-height: voting-end,
        yes-votes: u0,
        no-votes: u0,
        total-votes: u0,
        status: PROPOSAL_STATUS_ACTIVE,
        execution-delay: execution-delay,
        created-at: stacks-block-height,
        executed-at: none
      }
    )
    
    ;; Update member stats
    (map-set members
      { member: proposer }
      (merge member-data {
        proposals-created: (+ (get proposals-created member-data) u1),
        last-activity: stacks-block-height
      })
    )
    
    (var-set next-proposal-id (+ proposal-id u1))
    (ok proposal-id)
  )
)

;; Cast vote on proposal
(define-public (vote (proposal-id uint) (support bool))
  (let (
    (voter tx-sender)
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_PROPOSAL_NOT_FOUND))
    (member-data (unwrap! (map-get? members { member: voter }) ERR_NOT_MEMBER))
    (voting-power (get voting-power member-data))
  )
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (<= stacks-block-height (get voting-end-height proposal)) ERR_VOTING_CLOSED)
    (asserts! (is-eq (get status proposal) PROPOSAL_STATUS_ACTIVE) ERR_VOTING_CLOSED)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: voter })) ERR_ALREADY_VOTED)
    
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: voter }
      {
        vote: support,
        voting-power: voting-power,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update proposal vote counts
    (let (
      (current-yes (get yes-votes proposal))
      (current-no (get no-votes proposal))
      (current-total (get total-votes proposal))
      (new-yes (if support (+ current-yes voting-power) current-yes))
      (new-no (if support current-no (+ current-no voting-power)))
      (new-total (+ current-total voting-power))
    )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal {
          yes-votes: new-yes,
          no-votes: new-no,
          total-votes: new-total
        })
      )
    )
    
    ;; Update member stats
    (map-set members
      { member: voter }
      (merge member-data {
        votes-cast: (+ (get votes-cast member-data) u1),
        last-activity: stacks-block-height
      })
    )
    
    (ok true)
  )
)

;; Finalize proposal after voting period
(define-public (finalize-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_PROPOSAL_NOT_FOUND))
    (yes-votes (get yes-votes proposal))
    (total-votes (get total-votes proposal))
    (quorum-met (>= total-votes (calculate-quorum-requirement)))
    (proposal-passed (proposal-passed? yes-votes total-votes))
  )
    (asserts! (is-eq (get status proposal) PROPOSAL_STATUS_ACTIVE) ERR_PROPOSAL_EXECUTED)
    (asserts! (> stacks-block-height (get voting-end-height proposal)) ERR_VOTING_PERIOD_ACTIVE)
    
    (let (
      (new-status (if (and quorum-met proposal-passed) PROPOSAL_STATUS_PASSED PROPOSAL_STATUS_FAILED))
    )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal {
          status: new-status
        })
      )
      
      (ok { passed: (is-eq new-status PROPOSAL_STATUS_PASSED), quorum-met: quorum-met })
    )
  )
)

;; Execute passed proposal
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_PROPOSAL_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status proposal) PROPOSAL_STATUS_PASSED) ERR_INVALID_AMOUNT)
    (asserts! (>= stacks-block-height (+ (get voting-end-height proposal) (get execution-delay proposal))) ERR_VOTING_PERIOD_ACTIVE)
    
    ;; Mark as executed
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal {
        status: PROPOSAL_STATUS_EXECUTED,
        executed-at: (some stacks-block-height)
      })
    )
    
    (ok true)
  )
)

;; Distribute rewards to active members
(define-public (distribute-rewards (recipient principal) (amount uint))
  (let (
    (member-data (unwrap! (map-get? members { member: recipient }) ERR_NOT_MEMBER))
    (reward-data (unwrap! (map-get? member-rewards { member: recipient }) ERR_NOT_MEMBER))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    
    ;; Update rewards
    (map-set member-rewards
      { member: recipient }
      (merge reward-data {
        pending-rewards: (+ (get pending-rewards reward-data) amount)
      })
    )
    
    (ok true)
  )
)

;; Claim pending rewards
(define-public (claim-rewards)
  (let (
    (member tx-sender)
    (member-data (unwrap! (map-get? members { member: member }) ERR_NOT_MEMBER))
    (reward-data (unwrap! (map-get? member-rewards { member: member }) ERR_NOT_MEMBER))
    (pending (get pending-rewards reward-data))
  )
    (asserts! (> pending u0) ERR_INVALID_AMOUNT)
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    
    ;; Transfer rewards
    (try! (stx-transfer? pending (as-contract tx-sender) member))
    
    ;; Update rewards record
    (map-set member-rewards
      { member: member }
      (merge reward-data {
        total-earned: (+ (get total-earned reward-data) pending),
        last-claimed: stacks-block-height,
        pending-rewards: u0
      })
    )
    
    (ok pending)
  )
)

;; Read-only functions

;; Get member information
(define-read-only (get-member (member principal))
  (map-get? members { member: member })
)

;; Get proposal information
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get vote information
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get member rewards
(define-read-only (get-member-rewards (member principal))
  (map-get? member-rewards { member: member })
)

;; Get DAO statistics
(define-read-only (get-dao-stats)
  {
    total-members: (var-get total-members),
    total-stake: (var-get total-stake),
    next-proposal-id: (var-get next-proposal-id),
    treasury-balance: (var-get treasury-balance),
    reward-pool: (var-get reward-pool)
  }
)
