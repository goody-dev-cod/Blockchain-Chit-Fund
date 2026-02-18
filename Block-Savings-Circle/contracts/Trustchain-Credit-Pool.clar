;; P2P Lending Circles Smart Contract
;; A decentralized rotating savings and credit association (ROSCA)

;; ===== CONSTANTS =====
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-CIRCLE-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-MEMBER (err u102))
(define-constant ERR-NOT-MEMBER (err u103))
(define-constant ERR-CIRCLE-FULL (err u104))
(define-constant ERR-INVALID-AMOUNT (err u105))
(define-constant ERR-ALREADY-PAID (err u106))
(define-constant ERR-NOT-ACTIVE (err u107))
(define-constant ERR-ROUND-NOT-COMPLETE (err u108))
(define-constant ERR-INVALID-RECIPIENT (err u109))
(define-constant ERR-INSUFFICIENT-FUNDS (err u110))
(define-constant ERR-CIRCLE-EXISTS (err u111))
(define-constant ERR-COOLDOWN-ACTIVE (err u112))
(define-constant ERR-REPUTATION-TOO-LOW (err u113))
(define-constant ERR-INVALID-PARAMS (err u114))
(define-constant ERR-DISPUTE-OPEN (err u115))
(define-constant ERR-NO-DISPUTE (err u116))
(define-constant ERR-PAYOUT-ALREADY-RECEIVED (err u117))
(define-constant ERR-ROUND-IN-PROGRESS (err u118))

(define-constant MAX-MEMBERS u20)
(define-constant MIN-MEMBERS u2)
(define-constant MIN-CONTRIBUTION u1000000) ;; 1 STX in microSTX
(define-constant PENALTY-RATE u10) ;; 10% penalty on missed payments
(define-constant MIN-REPUTATION u50)
(define-constant COOLDOWN-BLOCKS u144) ;; ~1 day in blocks
(define-constant DISPUTE-WINDOW u1008) ;; ~7 days in blocks
(define-constant MAX-REPUTATION-SCORE u1000)

;; ===== DATA VARS =====
(define-data-var circle-nonce uint u0)
(define-data-var total-circles uint u0)
(define-data-var platform-fee-rate uint u2) ;; 2% platform fee
(define-data-var platform-balance uint u0)

;; ===== DATA MAPS =====

(define-map circles uint {
  creator: principal,
  name: (string-ascii 64),
  contribution-amount: uint,
  max-members: uint,
  current-members: uint,
  current-round: uint,
  total-rounds: uint,
  status: (string-ascii 16),
  created-at: uint,
  round-deadline: uint,
  round-interval: uint,
  collateral-required: bool,
  treasury: uint
})

(define-map circle-members { circle-id: uint, member: principal } {
  joined-at: uint,
  contributions-made: uint,
  has-received-payout: bool,
  payout-round: uint,
  missed-payments: uint,
  collateral-deposited: uint,
  is-active: bool,
  last-payment-block: uint
})

(define-map round-payments { circle-id: uint, round: uint, member: principal } bool)
(define-map round-recipients { circle-id: uint, round: uint } principal)
(define-map circle-member-index { circle-id: uint, index: uint } principal)

(define-map member-reputation principal {
  score: uint,
  total-circles-completed: uint,
  total-missed-payments: uint,
  total-contributions: uint,
  last-activity: uint
})

(define-map disputes uint {
  circle-id: uint,
  round: uint,
  raised-by: principal,
  against: principal,
  reason: (string-ascii 256),
  status: (string-ascii 16),
  raised-at: uint,
  resolved-at: uint,
  resolution: (string-ascii 256)
})

(define-data-var dispute-nonce uint u0)
(define-map circle-active-dispute uint uint)
(define-map collateral-vault { circle-id: uint, member: principal } uint)
(define-map member-cooldown principal uint)

;; ===== PRIVATE HELPER FUNCTIONS =====

(define-private (current-block)
  stacks-block-height
)

(define-private (uint-min (a uint) (b uint))
  (if (<= a b) a b)
)

(define-private (uint-max (a uint) (b uint))
  (if (>= a b) a b)
)

(define-private (safe-sub (a uint) (b uint))
  (if (>= a b) (- a b) u0)
)

(define-private (get-member-reputation-score (member principal))
  (default-to u100 (get score (map-get? member-reputation member)))
)

(define-private (initialize-reputation (member principal))
  (if (is-none (map-get? member-reputation member))
    (map-set member-reputation member {
      score: u100,
      total-circles-completed: u0,
      total-missed-payments: u0,
      total-contributions: u0,
      last-activity: (current-block)
    })
    true
  )
)

(define-private (update-reputation-on-payment (member principal) (amount uint))
  (let (
    (current (default-to
      { score: u100, total-circles-completed: u0, total-missed-payments: u0, total-contributions: u0, last-activity: u0 }
      (map-get? member-reputation member)))
    (new-score (uint-min MAX-REPUTATION-SCORE (+ (get score current) u2)))
  )
    (map-set member-reputation member (merge current {
      score: new-score,
      total-contributions: (+ (get total-contributions current) amount),
      last-activity: (current-block)
    }))
  )
)

(define-private (update-reputation-on-miss (member principal))
  (let (
    (current (default-to
      { score: u100, total-circles-completed: u0, total-missed-payments: u0, total-contributions: u0, last-activity: u0 }
      (map-get? member-reputation member)))
    (new-score (safe-sub (get score current) u10))
  )
    (map-set member-reputation member (merge current {
      score: new-score,
      total-missed-payments: (+ (get total-missed-payments current) u1),
      last-activity: (current-block)
    }))
  )
)

(define-private (update-reputation-on-completion (member principal))
  (let (
    (current (default-to
      { score: u100, total-circles-completed: u0, total-missed-payments: u0, total-contributions: u0, last-activity: u0 }
      (map-get? member-reputation member)))
    (new-score (uint-min MAX-REPUTATION-SCORE (+ (get score current) u20)))
  )
    (map-set member-reputation member (merge current {
      score: new-score,
      total-circles-completed: (+ (get total-circles-completed current) u1),
      last-activity: (current-block)
    }))
  )
)

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-rate)) u100)
)

(define-private (calculate-penalty (amount uint))
  (/ (* amount PENALTY-RATE) u100)
)

(define-private (is-circle-member (circle-id uint) (member principal))
  (match (map-get? circle-members { circle-id: circle-id, member: member })
    info (get is-active info)
    false
  )
)

(define-private (has-paid-this-round (circle-id uint) (round uint) (member principal))
  (default-to false (map-get? round-payments { circle-id: circle-id, round: round, member: member }))
)

(define-private (count-payment-fold (idx uint) (acc { circle-id: uint, round: uint, max-idx: uint, count: uint }))
  (if (>= idx (get max-idx acc))
    acc
    (match (map-get? circle-member-index { circle-id: (get circle-id acc), index: idx })
      member (if (has-paid-this-round (get circle-id acc) (get round acc) member)
                (merge acc { count: (+ (get count acc) u1) })
                acc)
      acc
    )
  )
)

(define-private (count-payments-for-round (circle-id uint) (round uint) (max-idx uint))
  (get count
    (fold count-payment-fold
      (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9 u10 u11 u12 u13 u14 u15 u16 u17 u18 u19)
      { circle-id: circle-id, round: round, max-idx: max-idx, count: u0 }
    )
  )
)

(define-private (release-collateral-internal (circle-id uint) (member principal))
  (let ((collateral (default-to u0 (map-get? collateral-vault { circle-id: circle-id, member: member }))))
    (if (> collateral u0)
      (match (as-contract (stx-transfer? collateral tx-sender member))
        success (begin
          (map-set collateral-vault { circle-id: circle-id, member: member } u0)
          true
        )
        err false
      )
      false
    )
  )
)

(define-private (finalize-member-fold (idx uint) (acc { circle-id: uint, max-idx: uint }))
  (if (>= idx (get max-idx acc))
    acc
    (match (map-get? circle-member-index { circle-id: (get circle-id acc), index: idx })
      member (begin
        (update-reputation-on-completion member)
        (release-collateral-internal (get circle-id acc) member)
        acc
      )
      acc
    )
  )
)

;; Returns bool to keep type consistent for if-arm usage
(define-private (finalize-circle (circle-id uint) (member-count uint))
  (begin
    (fold finalize-member-fold
      (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9 u10 u11 u12 u13 u14 u15 u16 u17 u18 u19)
      { circle-id: circle-id, max-idx: member-count }
    )
    true
  )
)

;; ===== PUBLIC FUNCTIONS =====

(define-public (create-circle
  (name (string-ascii 64))
  (contribution-amount uint)
  (max-members uint)
  (round-interval uint)
  (collateral-required bool))
  (begin
    ;; Validate name is non-empty before storing
    (asserts! (> (len name) u0) ERR-INVALID-PARAMS)
    (asserts! (>= contribution-amount MIN-CONTRIBUTION) ERR-INVALID-AMOUNT)
    (asserts! (and (>= max-members MIN-MEMBERS) (<= max-members MAX-MEMBERS)) ERR-INVALID-PARAMS)
    (asserts! (> round-interval u0) ERR-INVALID-PARAMS)
    (asserts! (>= (get-member-reputation-score tx-sender) MIN-REPUTATION) ERR-REPUTATION-TOO-LOW)
    (asserts! (is-eq (default-to u0 (map-get? member-cooldown tx-sender)) u0) ERR-COOLDOWN-ACTIVE)
    (let ((circle-id (+ (var-get circle-nonce) u1)))
      (var-set circle-nonce circle-id)
      (var-set total-circles (+ (var-get total-circles) u1))
      (map-set circles circle-id {
        creator: tx-sender,
        name: name,
        contribution-amount: contribution-amount,
        max-members: max-members,
        current-members: u0,
        current-round: u0,
        total-rounds: max-members,
        status: "open",
        created-at: (current-block),
        round-deadline: u0,
        round-interval: round-interval,
        collateral-required: collateral-required,
        treasury: u0
      })
      (initialize-reputation tx-sender)
      (ok circle-id)
    )
  )
)

(define-public (join-circle (circle-id uint) (collateral uint))
  (let (
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
    (member-count (get current-members circle))
  )
    (asserts! (is-eq (get status circle) "open") ERR-NOT-ACTIVE)
    (asserts! (< member-count (get max-members circle)) ERR-CIRCLE-FULL)
    (asserts! (is-none (map-get? circle-members { circle-id: circle-id, member: tx-sender })) ERR-ALREADY-MEMBER)
    (asserts! (>= (get-member-reputation-score tx-sender) MIN-REPUTATION) ERR-REPUTATION-TOO-LOW)
    (asserts! (is-eq (default-to u0 (map-get? member-cooldown tx-sender)) u0) ERR-COOLDOWN-ACTIVE)
    (if (get collateral-required circle)
      (begin
        (asserts! (>= collateral (get contribution-amount circle)) ERR-INVALID-AMOUNT)
        (try! (stx-transfer? collateral tx-sender (as-contract tx-sender)))
        (map-set collateral-vault { circle-id: circle-id, member: tx-sender } collateral)
      )
      true
    )
    (initialize-reputation tx-sender)
    (map-set circle-members { circle-id: circle-id, member: tx-sender } {
      joined-at: (current-block),
      contributions-made: u0,
      has-received-payout: false,
      payout-round: u0,
      missed-payments: u0,
      collateral-deposited: (if (get collateral-required circle) collateral u0),
      is-active: true,
      last-payment-block: u0
    })
    (map-set circle-member-index { circle-id: circle-id, index: member-count } tx-sender)
    (map-set circles circle-id (merge circle { current-members: (+ member-count u1) }))
    (ok true)
  )
)

(define-public (start-circle (circle-id uint))
  (let ((circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND)))
    (asserts! (is-eq tx-sender (get creator circle)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status circle) "open") ERR-NOT-ACTIVE)
    (asserts! (>= (get current-members circle) MIN-MEMBERS) ERR-INVALID-PARAMS)
    (map-set circles circle-id (merge circle {
      status: "active",
      current-round: u1,
      total-rounds: (get current-members circle),
      round-deadline: (+ (current-block) (get round-interval circle))
    }))
    (ok true)
  )
)

(define-public (set-round-recipient (circle-id uint) (recipient principal))
  (let (
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
    (round (get current-round circle))
  )
    (asserts! (is-eq tx-sender (get creator circle)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status circle) "active") ERR-NOT-ACTIVE)
    (asserts! (is-circle-member circle-id recipient) ERR-NOT-MEMBER)
    (asserts! (is-none (map-get? round-recipients { circle-id: circle-id, round: round })) ERR-ROUND-IN-PROGRESS)
    (let ((recipient-info (unwrap! (map-get? circle-members { circle-id: circle-id, member: recipient }) ERR-NOT-MEMBER)))
      (asserts! (not (get has-received-payout recipient-info)) ERR-PAYOUT-ALREADY-RECEIVED)
    )
    (map-set round-recipients { circle-id: circle-id, round: round } recipient)
    (ok true)
  )
)

(define-public (contribute (circle-id uint))
  (let (
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
    (round (get current-round circle))
    (amount (get contribution-amount circle))
    (member-info (unwrap! (map-get? circle-members { circle-id: circle-id, member: tx-sender }) ERR-NOT-MEMBER))
  )
    (asserts! (is-eq (get status circle) "active") ERR-NOT-ACTIVE)
    (asserts! (get is-active member-info) ERR-NOT-MEMBER)
    (asserts! (not (has-paid-this-round circle-id round tx-sender)) ERR-ALREADY-PAID)
    (asserts! (is-none (map-get? circle-active-dispute circle-id)) ERR-DISPUTE-OPEN)
    (let (
      (fee (calculate-platform-fee amount))
      (net-amount (safe-sub amount fee))
    )
      (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
      (var-set platform-balance (+ (var-get platform-balance) fee))
      (map-set round-payments { circle-id: circle-id, round: round, member: tx-sender } true)
      (map-set circle-members { circle-id: circle-id, member: tx-sender }
        (merge member-info {
          contributions-made: (+ (get contributions-made member-info) u1),
          last-payment-block: (current-block)
        })
      )
      (map-set circles circle-id (merge circle { treasury: (+ (get treasury circle) net-amount) }))
      (update-reputation-on-payment tx-sender amount)
      (ok true)
    )
  )
)

(define-public (process-payout (circle-id uint))
  (let (
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
    (round (get current-round circle))
    (recipient (unwrap! (map-get? round-recipients { circle-id: circle-id, round: round }) ERR-INVALID-RECIPIENT))
    (member-count (get current-members circle))
    (payments-count (count-payments-for-round circle-id round member-count))
  )
    (asserts! (is-eq (get status circle) "active") ERR-NOT-ACTIVE)
    (asserts! (is-none (map-get? circle-active-dispute circle-id)) ERR-DISPUTE-OPEN)
    (asserts! (>= payments-count member-count) ERR-ROUND-NOT-COMPLETE)
    (let (
      (payout-amount (get treasury circle))
      (recipient-info (unwrap! (map-get? circle-members { circle-id: circle-id, member: recipient }) ERR-NOT-MEMBER))
      (is-last-round (>= round (get total-rounds circle)))
    )
      (try! (as-contract (stx-transfer? payout-amount tx-sender recipient)))
      (map-set circle-members { circle-id: circle-id, member: recipient }
        (merge recipient-info {
          has-received-payout: true,
          payout-round: round
        })
      )
      ;; Separate the two branches so both evaluate to bool
      (if is-last-round
        (begin
          (map-set circles circle-id (merge circle { status: "completed", treasury: u0 }))
          (finalize-circle circle-id member-count)
        )
        (begin
          (map-set circles circle-id (merge circle {
            current-round: (+ round u1),
            treasury: u0,
            round-deadline: (+ (current-block) (get round-interval circle))
          }))
          true
        )
      )
      (ok payout-amount)
    )
  )
)

(define-public (penalize-missed-payment (circle-id uint) (delinquent principal))
  (let (
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
    (round (get current-round circle))
    (member-info (unwrap! (map-get? circle-members { circle-id: circle-id, member: delinquent }) ERR-NOT-MEMBER))
  )
    (asserts! (is-eq (get status circle) "active") ERR-NOT-ACTIVE)
    (asserts! (> (current-block) (get round-deadline circle)) ERR-ROUND-NOT-COMPLETE)
    (asserts! (not (has-paid-this-round circle-id round delinquent)) ERR-ALREADY-PAID)
    (asserts! (get is-active member-info) ERR-NOT-MEMBER)
    (let (
      (collateral (default-to u0 (map-get? collateral-vault { circle-id: circle-id, member: delinquent })))
      (penalty (calculate-penalty (get contribution-amount circle)))
      (new-missed (+ (get missed-payments member-info) u1))
    )
      (if (and (> collateral u0) (>= collateral penalty))
        (begin
          (map-set collateral-vault { circle-id: circle-id, member: delinquent } (safe-sub collateral penalty))
          (map-set circles circle-id (merge circle { treasury: (+ (get treasury circle) penalty) }))
        )
        true
      )
      (map-set circle-members { circle-id: circle-id, member: delinquent }
        (merge member-info {
          missed-payments: new-missed,
          is-active: (< new-missed u3)
        })
      )
      (update-reputation-on-miss delinquent)
      (if (>= new-missed u3)
        (map-set member-cooldown delinquent (+ (current-block) COOLDOWN-BLOCKS))
        true
      )
      (ok true)
    )
  )
)

(define-public (raise-dispute (circle-id uint) (against principal) (reason (string-ascii 256)))
  (let ((circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND)))
    (asserts! (is-eq (get status circle) "active") ERR-NOT-ACTIVE)
    (asserts! (is-circle-member circle-id tx-sender) ERR-NOT-MEMBER)
    (asserts! (is-circle-member circle-id against) ERR-NOT-MEMBER)
    (asserts! (is-none (map-get? circle-active-dispute circle-id)) ERR-DISPUTE-OPEN)
    ;; Validate reason is non-empty before storing
    (asserts! (> (len reason) u0) ERR-INVALID-PARAMS)
    (let ((dispute-id (+ (var-get dispute-nonce) u1)))
      (var-set dispute-nonce dispute-id)
      (map-set disputes dispute-id {
        circle-id: circle-id,
        round: (get current-round circle),
        raised-by: tx-sender,
        against: against,
        reason: reason,
        status: "open",
        raised-at: (current-block),
        resolved-at: u0,
        resolution: ""
      })
      (map-set circle-active-dispute circle-id dispute-id)
      (map-set circles circle-id (merge circle { status: "paused" }))
      (ok dispute-id)
    )
  )
)

(define-public (resolve-dispute (dispute-id uint) (resolution (string-ascii 256)) (in-favor-of-raiser bool))
  (let (
    (dispute (unwrap! (map-get? disputes dispute-id) ERR-NO-DISPUTE))
    (circle-id (get circle-id dispute))
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status dispute) "open") ERR-NO-DISPUTE)
    (map-set disputes dispute-id (merge dispute {
      status: "resolved",
      resolved-at: (current-block),
      resolution: resolution
    }))
    (map-delete circle-active-dispute circle-id)
    (map-set circles circle-id (merge circle { status: "active" }))
    (if (not in-favor-of-raiser)
      (update-reputation-on-miss (get raised-by dispute))
      (update-reputation-on-miss (get against dispute))
    )
    (ok true)
  )
)

(define-public (leave-circle (circle-id uint))
  (let (
    (circle (unwrap! (map-get? circles circle-id) ERR-CIRCLE-NOT-FOUND))
    (member-info (unwrap! (map-get? circle-members { circle-id: circle-id, member: tx-sender }) ERR-NOT-MEMBER))
  )
    (asserts! (is-eq (get status circle) "open") ERR-NOT-ACTIVE)
    (asserts! (get is-active member-info) ERR-NOT-MEMBER)
    (asserts! (not (is-eq tx-sender (get creator circle))) ERR-NOT-AUTHORIZED)
    (let ((collateral (default-to u0 (map-get? collateral-vault { circle-id: circle-id, member: tx-sender }))))
      (if (> collateral u0)
        (begin
          (try! (as-contract (stx-transfer? collateral tx-sender tx-sender)))
          (map-set collateral-vault { circle-id: circle-id, member: tx-sender } u0)
        )
        true
      )
      (map-set circle-members { circle-id: circle-id, member: tx-sender }
        (merge member-info { is-active: false })
      )
      (map-set circles circle-id (merge circle { current-members: (safe-sub (get current-members circle) u1) }))
      (ok true)
    )
  )
)

(define-public (withdraw-platform-fees (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= amount (var-get platform-balance)) ERR-INSUFFICIENT-FUNDS)
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (var-set platform-balance (safe-sub (var-get platform-balance) amount))
    (ok true)
  )
)

(define-public (set-platform-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-rate u10) ERR-INVALID-PARAMS)
    (var-set platform-fee-rate new-rate)
    (ok true)
  )
)

;; ===== READ-ONLY FUNCTIONS =====

(define-read-only (get-circle (circle-id uint))
  (map-get? circles circle-id)
)

(define-read-only (get-member-info (circle-id uint) (member principal))
  (map-get? circle-members { circle-id: circle-id, member: member })
)

(define-read-only (get-reputation (member principal))
  (default-to {
    score: u100,
    total-circles-completed: u0,
    total-missed-payments: u0,
    total-contributions: u0,
    last-activity: u0
  } (map-get? member-reputation member))
)

(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes dispute-id)
)

(define-read-only (get-circle-dispute (circle-id uint))
  (match (map-get? circle-active-dispute circle-id)
    dispute-id (map-get? disputes dispute-id)
    none
  )
)

(define-read-only (get-round-recipient (circle-id uint) (round uint))
  (map-get? round-recipients { circle-id: circle-id, round: round })
)

(define-read-only (get-collateral (circle-id uint) (member principal))
  (default-to u0 (map-get? collateral-vault { circle-id: circle-id, member: member }))
)

(define-read-only (get-payment-status (circle-id uint) (round uint) (member principal))
  (default-to false (map-get? round-payments { circle-id: circle-id, round: round, member: member }))
)

(define-read-only (get-platform-balance)
  (var-get platform-balance)
)

(define-read-only (get-total-circles)
  (var-get total-circles)
)

(define-read-only (get-cooldown-status (member principal))
  (let ((cooldown-end (default-to u0 (map-get? member-cooldown member))))
    {
      in-cooldown: (> cooldown-end stacks-block-height),
      cooldown-ends-at: cooldown-end
    }
  )
)

(define-read-only (get-member-at-index (circle-id uint) (index uint))
  (map-get? circle-member-index { circle-id: circle-id, index: index })
)

(define-read-only (get-circle-payment-count (circle-id uint) (round uint))
  (match (map-get? circles circle-id)
    circle (count-payments-for-round circle-id round (get current-members circle))
    u0
  )
)
