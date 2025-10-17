;; HardDAO Governance Contract
;; Manages DAO proposals, voting, treasury, and member governance

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_AMOUNT (err u400))
(define-constant ERR_INSUFFICIENT_FUNDS (err u402))
(define-constant ERR_PROPOSAL_EXPIRED (err u405))
(define-constant ERR_PROPOSAL_NOT_ACTIVE (err u406))
(define-constant ERR_ALREADY_VOTED (err u407))
(define-constant ERR_INSUFFICIENT_VOTING_POWER (err u408))

;; Proposal status constants
(define-constant PROPOSAL_PENDING u0)
(define-constant PROPOSAL_ACTIVE u1)
(define-constant PROPOSAL_PASSED u2)
(define-constant PROPOSAL_REJECTED u3)
(define-constant PROPOSAL_EXECUTED u4)
(define-constant PROPOSAL_EXPIRED u5)

;; Proposal type constants
(define-constant PROPOSAL_TYPE_FUNDING u0)
(define-constant PROPOSAL_TYPE_PARAMETER_CHANGE u1)
(define-constant PROPOSAL_TYPE_MEMBER_MANAGEMENT u2)
(define-constant PROPOSAL_TYPE_TREASURY_MANAGEMENT u3)
(define-constant PROPOSAL_TYPE_GENERAL u4)

;; Member role constants
(define-constant ROLE_MEMBER u0)
(define-constant ROLE_MODERATOR u1)
(define-constant ROLE_ADMIN u2)

;; Governance parameters
(define-constant VOTING_PERIOD u2016) ;; blocks (~2 weeks)
(define-constant MINIMUM_QUORUM u1000) ;; minimum voting tokens required
(define-constant PROPOSAL_THRESHOLD u100) ;; minimum tokens to create proposal
(define-constant EXECUTION_DELAY u144) ;; blocks (~1 day delay after passing)

;; Data Variables
(define-data-var proposal-counter uint u0)
(define-data-var total-proposals uint u0)
(define-data-var total-members uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var governance-token-supply uint u1000000) ;; 1M governance tokens
(define-data-var min-proposal-threshold uint PROPOSAL_THRESHOLD)
(define-data-var voting-period-length uint VOTING_PERIOD)
(define-data-var quorum-threshold uint MINIMUM_QUORUM)
(define-data-var dao-initialized bool false)

;; Data Maps

;; DAO proposals
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 128),
    description: (string-ascii 512),
    proposal-type: uint,
    funding-amount: uint,
    recipient: (optional principal),
    status: uint,
    created-at: uint,
    voting-starts-at: uint,
    voting-ends-at: uint,
    executed-at: (optional uint),
    yes-votes: uint,
    no-votes: uint,
    total-voters: uint,
    quorum-reached: bool
  }
)

;; Individual votes on proposals
(define-map proposal-votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    voted-at: uint
  }
)

;; DAO member information
(define-map dao-members
  { member: principal }
  {
    role: uint,
    governance-tokens: uint,
    delegated-tokens: uint,
    delegate: (optional principal),
    joined-at: uint,
    proposals-created: uint,
    votes-cast: uint,
    reputation-score: uint,
    is-active: bool
  }
)

;; Delegation mapping
(define-map token-delegation
  { delegator: principal, delegate: principal }
  { amount: uint, created-at: uint }
)

;; Treasury operations tracking
(define-map treasury-operations
  { operation-id: uint }
  {
    operation-type: (string-ascii 32),
    amount: uint,
    recipient: (optional principal),
    proposal-id: (optional uint),
    executed-at: uint,
    executor: principal
  }
)

;; Member role permissions
(define-map role-permissions
  { role: uint }
  {
    can-create-proposals: bool,
    can-moderate: bool,
    can-manage-members: bool,
    can-execute-proposals: bool,
    voting-power-multiplier: uint
  }
)

;; Staking for governance participation
(define-map member-stakes
  { member: principal }
  { staked-amount: uint, staked-at: uint, unlock-height: uint }
)

;; Proposal execution queue
(define-map execution-queue
  { proposal-id: uint }
  { execution-height: uint, queued-at: uint }
)

;; Treasury fund allocation tracking
(define-map fund-allocations
  { allocation-id: uint }
  {
    purpose: (string-ascii 128),
    allocated-amount: uint,
    spent-amount: uint,
    proposal-id: uint,
    created-at: uint
  }
)

;; Helper Functions

;; Check if user is DAO member
(define-private (is-dao-member (user principal))
  (is-some (map-get? dao-members { member: user }))
)

;; Check if user has minimum role
(define-private (has-minimum-role (user principal) (min-role uint))
  (match (map-get? dao-members { member: user })
    member-data (>= (get role member-data) min-role)
    false
  )
)

;; Get user's total voting power (including delegated tokens)
(define-private (get-voting-power (user principal))
  (match (map-get? dao-members { member: user })
    member-data (+ (get governance-tokens member-data) (get delegated-tokens member-data))
    u0
  )
)

;; Check if proposal exists
(define-private (proposal-exists (proposal-id uint))
  (is-some (map-get? proposals { proposal-id: proposal-id }))
)

;; Check if proposal is active for voting
(define-private (is-proposal-active (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data (and 
      (is-eq (get status proposal-data) PROPOSAL_ACTIVE)
      (>= stacks-block-height (get voting-starts-at proposal-data))
      (<= stacks-block-height (get voting-ends-at proposal-data))
    )
    false
  )
)

;; Check if proposal has reached quorum
(define-private (check-quorum (yes-votes uint) (no-votes uint))
  (>= (+ yes-votes no-votes) (var-get quorum-threshold))
)

;; Calculate proposal result
(define-private (calculate-proposal-result (yes-votes uint) (no-votes uint))
  (and 
    (check-quorum yes-votes no-votes)
    (> yes-votes no-votes)
  )
)

;; Update member stats after voting
(define-private (update-member-voting-stats (member principal))
  (match (map-get? dao-members { member: member })
    member-data (map-set dao-members { member: member }
      (merge member-data { 
        votes-cast: (+ (get votes-cast member-data) u1),
        reputation-score: (+ (get reputation-score member-data) u10)
      })
    )
    false
  )
)

;; Public Functions

;; Initialize DAO with founding members
(define-public (initialize-dao)
  (begin
    (asserts! (not (var-get dao-initialized)) ERR_ALREADY_EXISTS)
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    ;; Set up role permissions
    (map-set role-permissions { role: ROLE_MEMBER }
      { can-create-proposals: true, can-moderate: false, can-manage-members: false, 
        can-execute-proposals: false, voting-power-multiplier: u1 }
    )
    
    (map-set role-permissions { role: ROLE_MODERATOR }
      { can-create-proposals: true, can-moderate: true, can-manage-members: false,
        can-execute-proposals: true, voting-power-multiplier: u2 }
    )
    
    (map-set role-permissions { role: ROLE_ADMIN }
      { can-create-proposals: true, can-moderate: true, can-manage-members: true,
        can-execute-proposals: true, voting-power-multiplier: u3 }
    )
    
    ;; Add contract owner as admin
    (map-set dao-members { member: CONTRACT_OWNER }
      {
        role: ROLE_ADMIN,
        governance-tokens: u10000,
        delegated-tokens: u0,
        delegate: none,
        joined-at: stacks-block-height,
        proposals-created: u0,
        votes-cast: u0,
        reputation-score: u1000,
        is-active: true
      }
    )
    
    (var-set total-members u1)
    (var-set dao-initialized true)
    (ok true)
  )
)

;; Join DAO as a member
(define-public (join-dao)
  (let (
    (existing-member (map-get? dao-members { member: tx-sender }))
  )
    (asserts! (var-get dao-initialized) (err u500))
    (asserts! (is-none existing-member) ERR_ALREADY_EXISTS)
    
    ;; Add new member with basic governance tokens
    (map-set dao-members { member: tx-sender }
      {
        role: ROLE_MEMBER,
        governance-tokens: u100, ;; Initial allocation
        delegated-tokens: u0,
        delegate: none,
        joined-at: stacks-block-height,
        proposals-created: u0,
        votes-cast: u0,
        reputation-score: u0,
        is-active: true
      }
    )
    
    (var-set total-members (+ (var-get total-members) u1))
    (ok true)
  )
)

;; Create a new governance proposal
(define-public (create-proposal
  (title (string-ascii 128))
  (description (string-ascii 512))
  (proposal-type uint)
  (funding-amount uint)
  (recipient (optional principal))
)
  (let (
    (proposal-id (+ (var-get proposal-counter) u1))
    (voting-power (get-voting-power tx-sender))
    (voting-starts-at (+ stacks-block-height u144)) ;; 1 day delay
    (voting-ends-at (+ voting-starts-at (var-get voting-period-length)))
  )
    (asserts! (is-dao-member tx-sender) ERR_UNAUTHORIZED)
    (asserts! (>= voting-power (var-get min-proposal-threshold)) ERR_INSUFFICIENT_VOTING_POWER)
    (asserts! (<= proposal-type PROPOSAL_TYPE_GENERAL) ERR_INVALID_AMOUNT)
    
    ;; Create the proposal
    (map-set proposals { proposal-id: proposal-id }
      {
        proposer: tx-sender,
        title: title,
        description: description,
        proposal-type: proposal-type,
        funding-amount: funding-amount,
        recipient: recipient,
        status: PROPOSAL_PENDING,
        created-at: stacks-block-height,
        voting-starts-at: voting-starts-at,
        voting-ends-at: voting-ends-at,
        executed-at: none,
        yes-votes: u0,
        no-votes: u0,
        total-voters: u0,
        quorum-reached: false
      }
    )
    
    ;; Update counters and proposer stats
    (var-set proposal-counter proposal-id)
    (var-set total-proposals (+ (var-get total-proposals) u1))
    
    (match (map-get? dao-members { member: tx-sender })
      member-data (map-set dao-members { member: tx-sender }
        (merge member-data { 
          proposals-created: (+ (get proposals-created member-data) u1)
        })
      )
      false
    )
    
    (ok proposal-id)
  )
)

;; Activate a proposal for voting
(define-public (activate-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq (get status proposal) PROPOSAL_PENDING) ERR_PROPOSAL_NOT_ACTIVE)
    (asserts! (>= stacks-block-height (get voting-starts-at proposal)) (err u409))
    
    ;; Activate the proposal
    (map-set proposals { proposal-id: proposal-id }
      (merge proposal { status: PROPOSAL_ACTIVE })
    )
    
    (ok true)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_NOT_FOUND))
    (existing-vote (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender }))
    (voting-power (get-voting-power tx-sender))
  )
    (asserts! (is-dao-member tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-proposal-active proposal-id) ERR_PROPOSAL_NOT_ACTIVE)
    (asserts! (is-none existing-vote) ERR_ALREADY_VOTED)
    (asserts! (> voting-power u0) ERR_INSUFFICIENT_VOTING_POWER)
    
    ;; Record the vote
    (map-set proposal-votes { proposal-id: proposal-id, voter: tx-sender }
      {
        vote: vote,
        voting-power: voting-power,
        voted-at: stacks-block-height
      }
    )
    
    ;; Update proposal vote counts
    (map-set proposals { proposal-id: proposal-id }
      (merge proposal {
        yes-votes: (if vote (+ (get yes-votes proposal) voting-power) (get yes-votes proposal)),
        no-votes: (if vote (get no-votes proposal) (+ (get no-votes proposal) voting-power)),
        total-voters: (+ (get total-voters proposal) u1),
        quorum-reached: (check-quorum 
          (if vote (+ (get yes-votes proposal) voting-power) (get yes-votes proposal))
          (if vote (get no-votes proposal) (+ (get no-votes proposal) voting-power))
        )
      })
    )
    
    ;; Update member voting stats
    (update-member-voting-stats tx-sender)
    
    (ok true)
  )
)

;; Finalize proposal after voting period ends
(define-public (finalize-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_NOT_FOUND))
    (proposal-passed (calculate-proposal-result (get yes-votes proposal) (get no-votes proposal)))
  )
    (asserts! (is-eq (get status proposal) PROPOSAL_ACTIVE) ERR_PROPOSAL_NOT_ACTIVE)
    (asserts! (> stacks-block-height (get voting-ends-at proposal)) (err u410))
    
    ;; Update proposal status based on results
    (map-set proposals { proposal-id: proposal-id }
      (merge proposal {
        status: (if proposal-passed PROPOSAL_PASSED PROPOSAL_REJECTED)
      })
    )
    
    ;; Queue for execution if passed
    (if proposal-passed
      (map-set execution-queue { proposal-id: proposal-id }
        {
          execution-height: (+ stacks-block-height EXECUTION_DELAY),
          queued-at: stacks-block-height
        }
      )
      true
    )
    
    (ok proposal-passed)
  )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_NOT_FOUND))
    (execution-info (unwrap! (map-get? execution-queue { proposal-id: proposal-id }) (err u412)))
  )
    (asserts! (is-eq (get status proposal) PROPOSAL_PASSED) ERR_PROPOSAL_NOT_ACTIVE)
    (asserts! (has-minimum-role tx-sender ROLE_MODERATOR) ERR_UNAUTHORIZED)
    
    ;; Check execution delay has passed
    (asserts! (>= stacks-block-height (get execution-height execution-info)) (err u411))
    
    ;; Execute based on proposal type
    (if (is-eq (get proposal-type proposal) PROPOSAL_TYPE_FUNDING)
      ;; Handle funding proposal
      (match (get recipient proposal)
        recipient-addr (begin
          ;; Transfer funds from treasury (simplified - would need actual STX transfer)
          (var-set treasury-balance (- (var-get treasury-balance) (get funding-amount proposal)))
          true
        )
        false
      )
      true ;; Other proposal types handled here
    )
    
    ;; Mark as executed
    (map-set proposals { proposal-id: proposal-id }
      (merge proposal {
        status: PROPOSAL_EXECUTED,
        executed-at: (some stacks-block-height)
      })
    )
    
    ;; Remove from execution queue
    (map-delete execution-queue { proposal-id: proposal-id })
    
    (ok true)
  )
)

;; Delegate voting power to another member
(define-public (delegate-voting-power (delegate principal) (amount uint))
  (let (
    (delegator-data (unwrap! (map-get? dao-members { member: tx-sender }) ERR_UNAUTHORIZED))
    (delegate-data (unwrap! (map-get? dao-members { member: delegate }) ERR_NOT_FOUND))
    (existing-delegation (map-get? token-delegation { delegator: tx-sender, delegate: delegate }))
  )
    (asserts! (<= amount (get governance-tokens delegator-data)) ERR_INSUFFICIENT_FUNDS)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (is-none existing-delegation) ERR_ALREADY_EXISTS)
    
    ;; Create delegation
    (map-set token-delegation { delegator: tx-sender, delegate: delegate }
      { amount: amount, created-at: stacks-block-height }
    )
    
    ;; Update delegator tokens
    (map-set dao-members { member: tx-sender }
      (merge delegator-data {
        governance-tokens: (- (get governance-tokens delegator-data) amount)
      })
    )
    
    ;; Update delegate's delegated tokens
    (map-set dao-members { member: delegate }
      (merge delegate-data {
        delegated-tokens: (+ (get delegated-tokens delegate-data) amount)
      })
    )
    
    (ok true)
  )
)

;; Withdraw funds from treasury (admin only)
(define-public (withdraw-treasury (amount uint) (recipient principal))
  (begin
    (asserts! (has-minimum-role tx-sender ROLE_ADMIN) ERR_UNAUTHORIZED)
    (asserts! (<= amount (var-get treasury-balance)) ERR_INSUFFICIENT_FUNDS)
    
    ;; Update treasury balance
    (var-set treasury-balance (- (var-get treasury-balance) amount))
    
    ;; Record operation
    (let ((op-id (+ (var-get proposal-counter) u10000)))
      (map-set treasury-operations { operation-id: op-id }
        {
          operation-type: "withdrawal",
          amount: amount,
          recipient: (some recipient),
          proposal-id: none,
          executed-at: stacks-block-height,
          executor: tx-sender
        }
      )
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get member information
(define-read-only (get-member (member principal))
  (map-get? dao-members { member: member })
)

;; Get member's vote on proposal
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

;; Get DAO statistics
(define-read-only (get-dao-stats)
  {
    total-proposals: (var-get total-proposals),
    total-members: (var-get total-members),
    treasury-balance: (var-get treasury-balance),
    governance-token-supply: (var-get governance-token-supply),
    is-initialized: (var-get dao-initialized)
  }
)

;; Get governance parameters
(define-read-only (get-governance-params)
  {
    min-proposal-threshold: (var-get min-proposal-threshold),
    voting-period-length: (var-get voting-period-length),
    quorum-threshold: (var-get quorum-threshold)
  }
)

;; Check if address is member
(define-read-only (is-member (address principal))
  (is-some (map-get? dao-members { member: address }))
)

;; Get user's current voting power
(define-read-only (get-user-voting-power (user principal))
  (get-voting-power user)
)

;; Admin functions

;; Update governance parameters (admin only)
(define-public (update-governance-params
  (new-proposal-threshold uint)
  (new-voting-period uint)
  (new-quorum-threshold uint)
)
  (begin
    (asserts! (has-minimum-role tx-sender ROLE_ADMIN) ERR_UNAUTHORIZED)
    (var-set min-proposal-threshold new-proposal-threshold)
    (var-set voting-period-length new-voting-period)
    (var-set quorum-threshold new-quorum-threshold)
    (ok true)
  )
)

;; Manage member roles (admin only)
(define-public (update-member-role (member principal) (new-role uint))
  (let (
    (member-data (unwrap! (map-get? dao-members { member: member }) ERR_NOT_FOUND))
  )
    (asserts! (has-minimum-role tx-sender ROLE_ADMIN) ERR_UNAUTHORIZED)
    (asserts! (<= new-role ROLE_ADMIN) ERR_INVALID_AMOUNT)
    
    (map-set dao-members { member: member }
      (merge member-data { role: new-role })
    )
    
    (ok true)
  )
)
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

