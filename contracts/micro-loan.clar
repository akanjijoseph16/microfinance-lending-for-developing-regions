
;; micro-loan
;; A comprehensive microfinance lending smart contract for developing regions
;; Handles loan applications, approvals, disbursements, and tracking

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u1001))
(define-constant ERR_LOAN_NOT_FOUND (err u1002))
(define-constant ERR_INSUFFICIENT_FUNDS (err u1003))
(define-constant ERR_INVALID_AMOUNT (err u1004))
(define-constant ERR_LOAN_ALREADY_EXISTS (err u1005))
(define-constant ERR_LOAN_NOT_APPROVED (err u1006))
(define-constant ERR_LOAN_ALREADY_DISBURSED (err u1007))
(define-constant ERR_INVALID_TERM (err u1008))
(define-constant ERR_LOAN_FULLY_REPAID (err u1009))
(define-constant ERR_INVALID_PAYMENT (err u1010))

(define-constant MIN_LOAN_AMOUNT u1000000) ;; 1 STX minimum
(define-constant MAX_LOAN_AMOUNT u100000000) ;; 100 STX maximum
(define-constant MIN_TERM_MONTHS u1)
(define-constant MAX_TERM_MONTHS u24)
(define-constant BASE_INTEREST_RATE u500) ;; 5% annual

;; loan statuses
(define-constant STATUS_PENDING u0)
(define-constant STATUS_APPROVED u1)
(define-constant STATUS_DISBURSED u2)
(define-constant STATUS_REPAID u3)
(define-constant STATUS_DEFAULTED u4)

;; data maps and vars
(define-data-var next-loan-id uint u1)
(define-data-var total-loans-issued uint u0)
(define-data-var total-amount-disbursed uint u0)
(define-data-var contract-balance uint u0)

;; loan structure
(define-map loans 
  { loan-id: uint }
  {
    borrower: principal,
    amount: uint,
    interest-rate: uint,
    term-months: uint,
    status: uint,
    application-block: uint,
    approval-block: (optional uint),
    disbursement-block: (optional uint),
    amount-repaid: uint,
    total-amount-due: uint,
    monthly-payment: uint,
    credit-score: uint
  }
)

;; borrower profile
(define-map borrower-profiles
  { borrower: principal }
  {
    total-loans: uint,
    active-loans: uint,
    total-borrowed: uint,
    total-repaid: uint,
    credit-score: uint,
    last-payment-block: uint,
    default-count: uint
  }
)

;; loan applications by borrower
(define-map borrower-loans
  { borrower: principal }
  { loan-ids: (list 10 uint) }
)

;; contract settings
(define-map contract-settings
  { key: (string-ascii 32) }
  { value: uint }
)

;; private functions
(define-private (calculate-monthly-payment (principal uint) (rate uint) (months uint))
  (let (
    (monthly-rate (/ rate u12))
    (payment-factor (+ u10000 monthly-rate))
    (payment-numerator (* principal payment-factor))
    (payment-denominator (- (pow payment-factor months) u1))
  )
  (/ (* payment-numerator u10000) payment-denominator)
  )
)

(define-private (calculate-total-amount-due (principal uint) (rate uint) (months uint))
  (let (
    (monthly-payment (calculate-monthly-payment principal rate months))
  )
  (* monthly-payment months)
  )
)

(define-private (get-credit-score (borrower principal))
  (default-to u600
    (get credit-score (map-get? borrower-profiles { borrower: borrower }))
  )
)

(define-private (update-borrower-profile (borrower principal) (loan-amount uint))
  (let (
    (existing-profile (default-to 
      { total-loans: u0, active-loans: u0, total-borrowed: u0, 
        total-repaid: u0, credit-score: u600, last-payment-block: u0, default-count: u0 }
      (map-get? borrower-profiles { borrower: borrower })
    ))
  )
  (begin
    (map-set borrower-profiles 
      { borrower: borrower }
      {
        total-loans: (+ (get total-loans existing-profile) u1),
        active-loans: (+ (get active-loans existing-profile) u1),
        total-borrowed: (+ (get total-borrowed existing-profile) loan-amount),
        total-repaid: (get total-repaid existing-profile),
        credit-score: (get credit-score existing-profile),
        last-payment-block: (get last-payment-block existing-profile),
        default-count: (get default-count existing-profile)
      }
    )
    true
  )
  )
)

(define-private (add-loan-to-borrower (borrower principal) (loan-id uint))
  (let (
    (existing-loans (default-to { loan-ids: (list) }
      (map-get? borrower-loans { borrower: borrower })
    ))
    (current-ids (get loan-ids existing-loans))
  )
  (begin
    (map-set borrower-loans
      { borrower: borrower }
      { loan-ids: (unwrap-panic (as-max-len? (append current-ids loan-id) u10)) }
    )
    true
  )
  )
)

;; public functions
(define-public (apply-for-loan (amount uint) (term-months uint))
  (let (
    (loan-id (var-get next-loan-id))
    (borrower tx-sender)
    (credit-score (get-credit-score borrower))
    (interest-rate (+ BASE_INTEREST_RATE (/ (- u850 credit-score) u10)))
    (total-due (calculate-total-amount-due amount interest-rate term-months))
    (monthly-payment (calculate-monthly-payment amount interest-rate term-months))
  )
  (asserts! (>= amount MIN_LOAN_AMOUNT) ERR_INVALID_AMOUNT)
  (asserts! (<= amount MAX_LOAN_AMOUNT) ERR_INVALID_AMOUNT)
  (asserts! (>= term-months MIN_TERM_MONTHS) ERR_INVALID_TERM)
  (asserts! (<= term-months MAX_TERM_MONTHS) ERR_INVALID_TERM)
  (asserts! (is-none (map-get? loans { loan-id: loan-id })) ERR_LOAN_ALREADY_EXISTS)
  
  (map-set loans
    { loan-id: loan-id }
    {
      borrower: borrower,
      amount: amount,
      interest-rate: interest-rate,
      term-months: term-months,
      status: STATUS_PENDING,
      application-block: block-height,
      approval-block: none,
      disbursement-block: none,
      amount-repaid: u0,
      total-amount-due: total-due,
      monthly-payment: monthly-payment,
      credit-score: credit-score
    }
  )
  
  (add-loan-to-borrower borrower loan-id)
  (var-set next-loan-id (+ loan-id u1))
  (ok loan-id)
  )
)

(define-public (approve-loan (loan-id uint))
  (let (
    (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR_LOAN_NOT_FOUND))
  )
  (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status loan) STATUS_PENDING) ERR_LOAN_NOT_APPROVED)
  
  (map-set loans
    { loan-id: loan-id }
    (merge loan {
      status: STATUS_APPROVED,
      approval-block: (some block-height)
    })
  )
  (ok true)
  )
)

(define-public (disburse-loan (loan-id uint))
  (let (
    (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR_LOAN_NOT_FOUND))
    (loan-amount (get amount loan))
  )
  (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status loan) STATUS_APPROVED) ERR_LOAN_NOT_APPROVED)
  (asserts! (>= (var-get contract-balance) loan-amount) ERR_INSUFFICIENT_FUNDS)
  
  (try! (as-contract (stx-transfer? loan-amount tx-sender (get borrower loan))))
  
  (map-set loans
    { loan-id: loan-id }
    (merge loan {
      status: STATUS_DISBURSED,
      disbursement-block: (some block-height)
    })
  )
  
  (update-borrower-profile (get borrower loan) loan-amount)
  (var-set total-loans-issued (+ (var-get total-loans-issued) u1))
  (var-set total-amount-disbursed (+ (var-get total-amount-disbursed) loan-amount))
  (var-set contract-balance (- (var-get contract-balance) loan-amount))
  (ok true)
  )
)

(define-public (make-payment (loan-id uint) (payment-amount uint))
  (let (
    (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR_LOAN_NOT_FOUND))
    (borrower (get borrower loan))
    (current-repaid (get amount-repaid loan))
    (total-due (get total-amount-due loan))
    (remaining-balance (- total-due current-repaid))
  )
  (asserts! (is-eq tx-sender borrower) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status loan) STATUS_DISBURSED) ERR_LOAN_NOT_APPROVED)
  (asserts! (> payment-amount u0) ERR_INVALID_PAYMENT)
  (asserts! (<= payment-amount remaining-balance) ERR_INVALID_PAYMENT)
  (asserts! (< current-repaid total-due) ERR_LOAN_FULLY_REPAID)
  
  (try! (stx-transfer? payment-amount tx-sender (as-contract tx-sender)))
  
  (let (
    (new-amount-repaid (+ current-repaid payment-amount))
    (new-status (if (>= new-amount-repaid total-due) STATUS_REPAID STATUS_DISBURSED))
  )
  (map-set loans
    { loan-id: loan-id }
    (merge loan {
      amount-repaid: new-amount-repaid,
      status: new-status
    })
  )
  
  (var-set contract-balance (+ (var-get contract-balance) payment-amount))
  (ok true)
  )
  )
)

(define-public (fund-contract (amount uint))
  (begin
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set contract-balance (+ (var-get contract-balance) amount))
    (ok true)
  )
)

;; read-only functions
(define-read-only (get-loan (loan-id uint))
  (map-get? loans { loan-id: loan-id })
)

(define-read-only (get-borrower-profile (borrower principal))
  (map-get? borrower-profiles { borrower: borrower })
)

(define-read-only (get-borrower-loans (borrower principal))
  (map-get? borrower-loans { borrower: borrower })
)

(define-read-only (get-contract-stats)
  {
    total-loans-issued: (var-get total-loans-issued),
    total-amount-disbursed: (var-get total-amount-disbursed),
    contract-balance: (var-get contract-balance),
    next-loan-id: (var-get next-loan-id)
  }
)

(define-read-only (calculate-payment-schedule (principal uint) (rate uint) (months uint))
  {
    monthly-payment: (calculate-monthly-payment principal rate months),
    total-amount-due: (calculate-total-amount-due principal rate months),
    total-interest: (- (calculate-total-amount-due principal rate months) principal)
  }
)

