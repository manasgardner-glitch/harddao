;; HardDAO Hardware Registry Contract
;; Manages hardware design submissions, ownership, licensing, and royalty distribution

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_AMOUNT (err u400))
(define-constant ERR_INSUFFICIENT_FUNDS (err u402))
(define-constant ERR_DESIGN_NOT_APPROVED (err u403))

;; Design status constants
(define-constant STATUS_PENDING u0)
(define-constant STATUS_APPROVED u1)
(define-constant STATUS_REJECTED u2)
(define-constant STATUS_ARCHIVED u3)

;; License type constants
(define-constant LICENSE_MIT u0)
(define-constant LICENSE_GPL u1)
(define-constant LICENSE_APACHE u2)
(define-constant LICENSE_CREATIVE_COMMONS u3)
(define-constant LICENSE_PROPRIETARY u4)

;; Data Variables
(define-data-var design-counter uint u0)
(define-data-var total-designs uint u0)
(define-data-var total-approved-designs uint u0)
(define-data-var contract-paused bool false)
(define-data-var minimum-stake uint u1000) ;; Minimum STX to stake for design submission

;; Data Maps

;; Design registry - stores core design information
(define-map designs
  { design-id: uint }
  {
    creator: principal,
    title: (string-ascii 128),
    description: (string-ascii 512),
    repository-url: (string-ascii 256),
    status: uint,
    created-at: uint,
    approved-at: (optional uint),
    funding-requested: uint,
    funding-raised: uint,
    license-type: uint,
    royalty-rate: uint, ;; basis points (100 = 1%)
    total-downloads: uint,
    rating-sum: uint,
    rating-count: uint
  }
)

;; Design tokens - tracks token ownership for each design
(define-map design-tokens
  { design-id: uint, holder: principal }
  { balance: uint }
)

;; Design token supply tracking
(define-map design-token-supply
  { design-id: uint }
  { total-supply: uint, circulating-supply: uint }
)

;; Royalty distribution tracking
(define-map royalty-balances
  { design-id: uint, beneficiary: principal }
  { amount: uint }
)

;; User profiles for contributors
(define-map user-profiles
  { user: principal }
  {
    designs-created: uint,
    designs-approved: uint,
    total-royalties-earned: uint,
    reputation-score: uint,
    joined-at: uint
  }
)

;; Design approval voting
(define-map approval-votes
  { design-id: uint, voter: principal }
  { vote: bool, voted-at: uint }
)

;; Design approval vote counts
(define-map approval-vote-counts
  { design-id: uint }
  { yes-votes: uint, no-votes: uint, total-voters: uint }
)

;; License terms for each design
(define-map license-terms
  { design-id: uint }
  {
    commercial-use: bool,
    attribution-required: bool,
    share-alike: bool,
    custom-terms: (string-ascii 256)
  }
)

;; Design ratings and reviews
(define-map design-ratings
  { design-id: uint, rater: principal }
  { rating: uint, review: (string-ascii 256), created-at: uint }
)

;; Revenue tracking for royalty distribution
(define-map design-revenue
  { design-id: uint }
  { total-revenue: uint, last-distribution: uint }
)

;; Helper Functions

;; Check if contract is paused
(define-private (is-contract-paused)
  (var-get contract-paused)
)

;; Check if user is contract owner
(define-private (is-contract-owner (user principal))
  (is-eq user CONTRACT_OWNER)
)

;; Check if design exists
(define-private (design-exists (design-id uint))
  (is-some (map-get? designs { design-id: design-id }))
)

;; Get design status
(define-private (get-design-status (design-id uint))
  (default-to STATUS_PENDING 
    (get status (map-get? designs { design-id: design-id })))
)

;; Calculate average rating for a design
(define-private (calculate-average-rating (rating-sum uint) (rating-count uint))
  (if (> rating-count u0)
    (/ rating-sum rating-count)
    u0
  )
)

;; Update user profile after design creation
(define-private (update-user-profile-on-create (user principal))
  (let (
    (existing-profile (default-to 
      { designs-created: u0, designs-approved: u0, total-royalties-earned: u0, 
        reputation-score: u0, joined-at: stacks-block-height }
      (map-get? user-profiles { user: user })
    ))
  )
    (map-set user-profiles { user: user }
      (merge existing-profile { 
        designs-created: (+ (get designs-created existing-profile) u1)
      })
    )
  )
)

;; Public Functions

;; Submit a new hardware design
(define-public (submit-design 
  (title (string-ascii 128))
  (description (string-ascii 512))
  (repository-url (string-ascii 256))
  (funding-requested uint)
  (license-type uint)
  (royalty-rate uint)
)
  (let (
    (design-id (+ (var-get design-counter) u1))
    (current-height stacks-block-height)
  )
    (asserts! (not (is-contract-paused)) (err u500))
    (asserts! (> funding-requested u0) ERR_INVALID_AMOUNT)
    (asserts! (<= royalty-rate u10000) ERR_INVALID_AMOUNT) ;; Max 100%
    (asserts! (<= license-type LICENSE_PROPRIETARY) ERR_INVALID_AMOUNT)
    
    ;; Create the design entry
    (map-set designs { design-id: design-id }
      {
        creator: tx-sender,
        title: title,
        description: description,
        repository-url: repository-url,
        status: STATUS_PENDING,
        created-at: current-height,
        approved-at: none,
        funding-requested: funding-requested,
        funding-raised: u0,
        license-type: license-type,
        royalty-rate: royalty-rate,
        total-downloads: u0,
        rating-sum: u0,
        rating-count: u0
      }
    )
    
    ;; Initialize vote counts
    (map-set approval-vote-counts { design-id: design-id }
      { yes-votes: u0, no-votes: u0, total-voters: u0 }
    )
    
    ;; Update counters and user profile
    (var-set design-counter design-id)
    (var-set total-designs (+ (var-get total-designs) u1))
    (update-user-profile-on-create tx-sender)
    
    (ok design-id)
  )
)

;; Vote on design approval
(define-public (vote-on-design (design-id uint) (vote bool))
  (let (
    (existing-vote (map-get? approval-votes { design-id: design-id, voter: tx-sender }))
    (vote-counts (default-to 
      { yes-votes: u0, no-votes: u0, total-voters: u0 }
      (map-get? approval-vote-counts { design-id: design-id })
    ))
  )
    (asserts! (design-exists design-id) ERR_NOT_FOUND)
    (asserts! (is-eq (get-design-status design-id) STATUS_PENDING) ERR_UNAUTHORIZED)
    (asserts! (is-none existing-vote) ERR_ALREADY_EXISTS)
    
    ;; Record the vote
    (map-set approval-votes { design-id: design-id, voter: tx-sender }
      { vote: vote, voted-at: stacks-block-height }
    )
    
    ;; Update vote counts
    (map-set approval-vote-counts { design-id: design-id }
      {
        yes-votes: (if vote (+ (get yes-votes vote-counts) u1) (get yes-votes vote-counts)),
        no-votes: (if vote (get no-votes vote-counts) (+ (get no-votes vote-counts) u1)),
        total-voters: (+ (get total-voters vote-counts) u1)
      }
    )
    
    (ok true)
  )
)

;; Approve design (requires majority vote or owner override)
(define-public (approve-design (design-id uint))
  (let (
    (design (unwrap! (map-get? designs { design-id: design-id }) ERR_NOT_FOUND))
    (vote-counts (default-to 
      { yes-votes: u0, no-votes: u0, total-voters: u0 }
      (map-get? approval-vote-counts { design-id: design-id })
    ))
    (majority-threshold (/ (get total-voters vote-counts) u2))
  )
    (asserts! (is-eq (get status design) STATUS_PENDING) ERR_UNAUTHORIZED)
    
    ;; Check if owner override or majority vote
    (asserts! (or 
      (is-contract-owner tx-sender)
      (> (get yes-votes vote-counts) majority-threshold)
    ) ERR_UNAUTHORIZED)
    
    ;; Update design status
    (map-set designs { design-id: design-id }
      (merge design { 
        status: STATUS_APPROVED,
        approved-at: (some stacks-block-height)
      })
    )
    
    ;; Initialize token supply (1000 tokens per design)
    (map-set design-token-supply { design-id: design-id }
      { total-supply: u1000, circulating-supply: u1000 }
    )
    
    ;; Give initial tokens to creator (70%)
    (map-set design-tokens { design-id: design-id, holder: (get creator design) }
      { balance: u700 }
    )
    
    ;; Update counters and creator profile
    (var-set total-approved-designs (+ (var-get total-approved-designs) u1))
    
    (let (
      (creator-profile (default-to 
        { designs-created: u0, designs-approved: u0, total-royalties-earned: u0, 
          reputation-score: u0, joined-at: stacks-block-height }
        (map-get? user-profiles { user: (get creator design) })
      ))
    )
      (map-set user-profiles { user: (get creator design) }
        (merge creator-profile { 
          designs-approved: (+ (get designs-approved creator-profile) u1),
          reputation-score: (+ (get reputation-score creator-profile) u100)
        })
      )
    )
    
    (ok true)
  )
)

;; Set license terms for an approved design
(define-public (set-license-terms 
  (design-id uint)
  (commercial-use bool)
  (attribution-required bool)
  (share-alike bool)
  (custom-terms (string-ascii 256))
)
  (let (
    (design (unwrap! (map-get? designs { design-id: design-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get creator design)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status design) STATUS_APPROVED) ERR_DESIGN_NOT_APPROVED)
    
    (map-set license-terms { design-id: design-id }
      {
        commercial-use: commercial-use,
        attribution-required: attribution-required,
        share-alike: share-alike,
        custom-terms: custom-terms
      }
    )
    
    (ok true)
  )
)

;; Transfer design tokens between users
(define-public (transfer-design-tokens (design-id uint) (recipient principal) (amount uint))
  (let (
    (sender-balance (default-to { balance: u0 } 
      (map-get? design-tokens { design-id: design-id, holder: tx-sender })))
    (recipient-balance (default-to { balance: u0 } 
      (map-get? design-tokens { design-id: design-id, holder: recipient })))
  )
    (asserts! (design-exists design-id) ERR_NOT_FOUND)
    (asserts! (is-eq (get-design-status design-id) STATUS_APPROVED) ERR_DESIGN_NOT_APPROVED)
    (asserts! (>= (get balance sender-balance) amount) ERR_INSUFFICIENT_FUNDS)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Update sender balance
    (map-set design-tokens { design-id: design-id, holder: tx-sender }
      { balance: (- (get balance sender-balance) amount) }
    )
    
    ;; Update recipient balance
    (map-set design-tokens { design-id: design-id, holder: recipient }
      { balance: (+ (get balance recipient-balance) amount) }
    )
    
    (ok true)
  )
)

;; Rate and review a design
(define-public (rate-design 
  (design-id uint) 
  (rating uint) 
  (review (string-ascii 256))
)
  (let (
    (design (unwrap! (map-get? designs { design-id: design-id }) ERR_NOT_FOUND))
    (existing-rating (map-get? design-ratings { design-id: design-id, rater: tx-sender }))
  )
    (asserts! (is-eq (get status design) STATUS_APPROVED) ERR_DESIGN_NOT_APPROVED)
    (asserts! (and (>= rating u1) (<= rating u5)) ERR_INVALID_AMOUNT)
    (asserts! (is-none existing-rating) ERR_ALREADY_EXISTS)
    
    ;; Add the rating
    (map-set design-ratings { design-id: design-id, rater: tx-sender }
      { rating: rating, review: review, created-at: stacks-block-height }
    )
    
    ;; Update design rating aggregates
    (map-set designs { design-id: design-id }
      (merge design {
        rating-sum: (+ (get rating-sum design) rating),
        rating-count: (+ (get rating-count design) u1)
      })
    )
    
    (ok true)
  )
)

;; Distribute royalties for a design
(define-public (distribute-royalties (design-id uint) (revenue-amount uint))
  (let (
    (design (unwrap! (map-get? designs { design-id: design-id }) ERR_NOT_FOUND))
    (token-supply (unwrap! (map-get? design-token-supply { design-id: design-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq (get status design) STATUS_APPROVED) ERR_DESIGN_NOT_APPROVED)
    (asserts! (> revenue-amount u0) ERR_INVALID_AMOUNT)
    
    ;; Update design revenue tracking
    (let (
      (current-revenue (default-to { total-revenue: u0, last-distribution: u0 }
        (map-get? design-revenue { design-id: design-id })))
    )
      (map-set design-revenue { design-id: design-id }
        {
          total-revenue: (+ (get total-revenue current-revenue) revenue-amount),
          last-distribution: stacks-block-height
        }
      )
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get design details
(define-read-only (get-design (design-id uint))
  (map-get? designs { design-id: design-id })
)

;; Get design token balance
(define-read-only (get-design-token-balance (design-id uint) (holder principal))
  (default-to u0 
    (get balance (map-get? design-tokens { design-id: design-id, holder: holder }))
  )
)

;; Get user profile
(define-read-only (get-user-profile (user principal))
  (map-get? user-profiles { user: user })
)

;; Get design license terms
(define-read-only (get-license-terms (design-id uint))
  (map-get? license-terms { design-id: design-id })
)

;; Get design rating
(define-read-only (get-design-rating (design-id uint))
  (match (map-get? designs { design-id: design-id })
    design-data (calculate-average-rating 
      (get rating-sum design-data) 
      (get rating-count design-data)
    )
    u0
  )
)

;; Get approval vote counts
(define-read-only (get-approval-votes (design-id uint))
  (map-get? approval-vote-counts { design-id: design-id })
)

;; Get contract stats
(define-read-only (get-contract-stats)
  {
    total-designs: (var-get total-designs),
    total-approved-designs: (var-get total-approved-designs),
    is-paused: (var-get contract-paused)
  }
)

;; Admin functions (Contract owner only)

;; Pause/unpause contract
(define-public (set-contract-paused (paused bool))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR_UNAUTHORIZED)
    (var-set contract-paused paused)
    (ok true)
  )
)

;; Update minimum stake requirement
(define-public (set-minimum-stake (amount uint))
  (begin
    (asserts! (is-contract-owner tx-sender) ERR_UNAUTHORIZED)
    (var-set minimum-stake amount)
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

