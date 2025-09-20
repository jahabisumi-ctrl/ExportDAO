;; Export Funding Contract
;; Manages funding applications, disbursement, and repayment tracking for exporters
;; Implements risk assessment and compliance tracking

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_AMOUNT (err u101))
(define-constant ERR_APPLICATION_NOT_FOUND (err u102))
(define-constant ERR_INSUFFICIENT_FUNDS (err u103))
(define-constant ERR_APPLICATION_ALREADY_PROCESSED (err u104))
(define-constant ERR_INVALID_STATUS (err u105))
(define-constant ERR_REPAYMENT_FAILED (err u106))
(define-constant ERR_ALREADY_EXISTS (err u107))
(define-constant ERR_CREDIT_SCORE_TOO_LOW (err u108))

;; Application status constants
(define-constant STATUS_PENDING u0)
(define-constant STATUS_APPROVED u1)
(define-constant STATUS_REJECTED u2)
(define-constant STATUS_DISBURSED u3)
(define-constant STATUS_REPAID u4)
(define-constant STATUS_DEFAULTED u5)

;; Minimum credit score required
(define-constant MIN_CREDIT_SCORE u600)

;; Data Maps and Variables

;; Track funding applications by application ID
(define-map funding-applications
  { application-id: uint }
  {
    exporter: principal,
    amount: uint,
    purpose: (string-ascii 256),
    export-destination: (string-ascii 64),
    requested-term: uint,
    credit-score: uint,
    collateral-value: uint,
    status: uint,
    created-at: uint,
    processed-at: (optional uint),
    disbursed-at: (optional uint),
    due-date: (optional uint)
  }
)

;; Track exporter profiles
(define-map exporter-profiles
  { exporter: principal }
  {
    company-name: (string-ascii 128),
    registration-number: (string-ascii 64),
    credit-score: uint,
    total-funded: uint,
    active-loans: uint,
    default-count: uint,
    last-updated: uint
  }
)

;; Track loan details
(define-map active-loans
  { loan-id: uint }
  {
    exporter: principal,
    principal-amount: uint,
    interest-rate: uint,
    remaining-balance: uint,
    monthly-payment: uint,
    next-payment-due: uint,
    payments-made: uint,
    total-payments: uint
  }
)

;; Track total funding pool
(define-data-var total-pool-balance uint u0)
(define-data-var next-application-id uint u1)
(define-data-var next-loan-id uint u1)
(define-data-var total-applications uint u0)
(define-data-var total-funded-amount uint u0)

;; Private Functions

;; Calculate interest rate based on credit score and term
(define-private (calculate-interest-rate (credit-score uint) (term uint))
  (let (
    (base-rate u500) ;; 5% base rate
    (score-adjustment (if (>= credit-score u800) u0 (if (>= credit-score u700) u200 u400)))
    (term-adjustment (if (<= term u12) u0 (if (<= term u24) u100 u200)))
  )
    (+ base-rate score-adjustment term-adjustment)
  )
)

;; Calculate monthly payment
(define-private (calculate-monthly-payment (principal uint) (rate uint) (term uint))
  (let (
    (monthly-rate (/ rate (* u100 u12)))
    (payment-factor (/ (* monthly-rate (pow u1 term)) (- (pow u1 term) u1)))
  )
    (/ (* principal payment-factor) u10000)
  )
)

;; Validate application data
(define-private (validate-application (amount uint) (term uint) (credit-score uint))
  (and
    (> amount u0)
    (>= credit-score MIN_CREDIT_SCORE)
    (and (>= term u3) (<= term u60)) ;; 3-60 months
    (<= amount u1000000000000) ;; Max 1 million STX
  )
)

;; Public Functions

;; Register exporter profile
(define-public (register-exporter (company-name (string-ascii 128)) (registration-number (string-ascii 64)) (initial-credit-score uint))
  (let (
    (exporter tx-sender)
  )
    (asserts! (is-none (map-get? exporter-profiles { exporter: exporter })) ERR_ALREADY_EXISTS)
    (asserts! (> (len company-name) u0) ERR_INVALID_AMOUNT)
    (asserts! (and (>= initial-credit-score u300) (<= initial-credit-score u850)) ERR_INVALID_AMOUNT)
    
    (map-set exporter-profiles
      { exporter: exporter }
      {
        company-name: company-name,
        registration-number: registration-number,
        credit-score: initial-credit-score,
        total-funded: u0,
        active-loans: u0,
        default-count: u0,
        last-updated: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Submit funding application
(define-public (submit-application (amount uint) (purpose (string-ascii 256)) (export-destination (string-ascii 64)) (term uint) (collateral-value uint))
  (let (
    (exporter tx-sender)
    (application-id (var-get next-application-id))
    (exporter-data (unwrap! (map-get? exporter-profiles { exporter: exporter }) ERR_UNAUTHORIZED))
    (credit-score (get credit-score exporter-data))
  )
    (asserts! (validate-application amount term credit-score) ERR_INVALID_AMOUNT)
    (asserts! (> (len purpose) u0) ERR_INVALID_AMOUNT)
    
    (map-set funding-applications
      { application-id: application-id }
      {
        exporter: exporter,
        amount: amount,
        purpose: purpose,
        export-destination: export-destination,
        requested-term: term,
        credit-score: credit-score,
        collateral-value: collateral-value,
        status: STATUS_PENDING,
        created-at: stacks-block-height,
        processed-at: none,
        disbursed-at: none,
        due-date: none
      }
    )
    
    (var-set next-application-id (+ application-id u1))
    (var-set total-applications (+ (var-get total-applications) u1))
    (ok application-id)
  )
)

;; Process application (approve/reject) - can only be called by contract owner or governance
(define-public (process-application (application-id uint) (approved bool))
  (let (
    (application (unwrap! (map-get? funding-applications { application-id: application-id }) ERR_APPLICATION_NOT_FOUND))
    (current-status (get status application))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-eq current-status STATUS_PENDING) ERR_APPLICATION_ALREADY_PROCESSED)
    
    (map-set funding-applications
      { application-id: application-id }
      (merge application {
        status: (if approved STATUS_APPROVED STATUS_REJECTED),
        processed-at: (some stacks-block-height)
      })
    )
    (ok approved)
  )
)

;; Disburse approved funding
(define-public (disburse-funds (application-id uint))
  (let (
    (application (unwrap! (map-get? funding-applications { application-id: application-id }) ERR_APPLICATION_NOT_FOUND))
    (amount (get amount application))
    (exporter (get exporter application))
    (term (get requested-term application))
    (credit-score (get credit-score application))
    (loan-id (var-get next-loan-id))
    (interest-rate (calculate-interest-rate credit-score term))
    (monthly-payment (calculate-monthly-payment amount interest-rate term))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status application) STATUS_APPROVED) ERR_INVALID_STATUS)
    (asserts! (>= (var-get total-pool-balance) amount) ERR_INSUFFICIENT_FUNDS)
    
    ;; Transfer funds to exporter
    (try! (stx-transfer? amount (as-contract tx-sender) exporter))
    
    ;; Update application status
    (map-set funding-applications
      { application-id: application-id }
      (merge application {
        status: STATUS_DISBURSED,
        disbursed-at: (some stacks-block-height),
        due-date: (some (+ stacks-block-height (* term u144))) ;; Assuming ~144 blocks per day
      })
    )
    
    ;; Create loan record
    (map-set active-loans
      { loan-id: loan-id }
      {
        exporter: exporter,
        principal-amount: amount,
        interest-rate: interest-rate,
        remaining-balance: amount,
        monthly-payment: monthly-payment,
        next-payment-due: (+ stacks-block-height u4320), ;; ~30 days
        payments-made: u0,
        total-payments: term
      }
    )
    
    ;; Update exporter profile
    (match (map-get? exporter-profiles { exporter: exporter })
      profile (map-set exporter-profiles
        { exporter: exporter }
        (merge profile {
          total-funded: (+ (get total-funded profile) amount),
          active-loans: (+ (get active-loans profile) u1),
          last-updated: stacks-block-height
        })
      )
      false ;; This shouldn't happen as we checked earlier
    )
    
    ;; Update contract state
    (var-set total-pool-balance (- (var-get total-pool-balance) amount))
    (var-set next-loan-id (+ loan-id u1))
    (var-set total-funded-amount (+ (var-get total-funded-amount) amount))
    
    (ok loan-id)
  )
)

;; Make loan payment
(define-public (make-payment (loan-id uint) (payment-amount uint))
  (let (
    (loan (unwrap! (map-get? active-loans { loan-id: loan-id }) ERR_APPLICATION_NOT_FOUND))
    (exporter (get exporter loan))
    (remaining-balance (get remaining-balance loan))
  )
    (asserts! (is-eq tx-sender exporter) ERR_UNAUTHORIZED)
    (asserts! (> payment-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (<= payment-amount remaining-balance) ERR_INVALID_AMOUNT)
    
    ;; Transfer payment from exporter
    (try! (stx-transfer? payment-amount exporter (as-contract tx-sender)))
    
    (let (
      (new-balance (- remaining-balance payment-amount))
      (payments-made (+ (get payments-made loan) u1))
    )
      ;; Update loan record
      (map-set active-loans
        { loan-id: loan-id }
        (merge loan {
          remaining-balance: new-balance,
          payments-made: payments-made,
          next-payment-due: (+ stacks-block-height u4320)
        })
      )
      
      ;; Update pool balance
      (var-set total-pool-balance (+ (var-get total-pool-balance) payment-amount))
      
      ;; If loan is fully paid, update exporter profile
      (if (is-eq new-balance u0)
        (match (map-get? exporter-profiles { exporter: exporter })
          profile (map-set exporter-profiles
            { exporter: exporter }
            (merge profile {
              active-loans: (- (get active-loans profile) u1),
              last-updated: stacks-block-height
            })
          )
          false
        )
        true
      )
      
      (ok new-balance)
    )
  )
)

;; Add funds to the pool (from DAO members)
(define-public (add-to-pool (amount uint))
  (begin
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set total-pool-balance (+ (var-get total-pool-balance) amount))
    (ok (var-get total-pool-balance))
  )
)

;; Read-only functions

;; Get application details
(define-read-only (get-application (application-id uint))
  (map-get? funding-applications { application-id: application-id })
)

;; Get exporter profile
(define-read-only (get-exporter-profile (exporter principal))
  (map-get? exporter-profiles { exporter: exporter })
)

;; Get loan details
(define-read-only (get-loan-details (loan-id uint))
  (map-get? active-loans { loan-id: loan-id })
)

;; Get pool balance
(define-read-only (get-pool-balance)
  (var-get total-pool-balance)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-applications: (var-get total-applications),
    total-funded-amount: (var-get total-funded-amount),
    current-pool-balance: (var-get total-pool-balance),
    next-application-id: (var-get next-application-id),
    next-loan-id: (var-get next-loan-id)
  }
)
