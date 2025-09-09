
;; repayment-tracker
;; Tracks loan repayment schedules, payments, penalties, and defaults
;; No cross-contract calls, standalone logic

;; constants
(define-constant ERR_UNAUTHORIZED (err u2001))
(define-constant ERR_SCHEDULE_NOT_FOUND (err u2002))
(define-constant ERR_INVALID_AMOUNT (err u2003))
(define-constant ERR_PAYMENT_TOO_SMALL (err u2004))
(define-constant ERR_ALREADY_DEFAULTED (err u2005))
(define-constant ERR_NOT_LATE (err u2006))
(define-constant ERR_PAYMENT_EXCEEDS_BALANCE (err u2007))

(define-constant MIN_PAYMENT u1)
(define-constant LATE_PENALTY_RATE u50)  ;; 0.5%
(define-constant MAX_PENALTY_RATE u500)  ;; 5%

;; data vars
(define-data-var total-payments uint u0)
(define-data-var total-penalties uint u0)

;; schedule structure
(define-map schedules
  { id: uint }
  {
    owner: principal,
    principal: uint,
    interest: uint,
    balance: uint,
    monthly-due: uint,
    last-paid-block: uint,
    status: uint,          ;; 0=active,1=completed,2=defaulted
    penalty-rate: uint,
    months-remaining: uint
  }
)

;; payments history (up to 100 entries per schedule)
(define-map payments
  { id: uint }
  {
    entries: (list 100 {
      amount: uint,
      block: uint,
      penalty: uint
    })
  }
)

(define-constant STATUS_ACTIVE u0)
(define-constant STATUS_COMPLETED u1)
(define-constant STATUS_DEFAULTED u2)

;; helpers
(define-private (max (a uint) (b uint))
  (if (> a b) a b)
)

(define-private (min (a uint) (b uint))
  (if (< a b) a b)
)

(define-private (append-payment (sid uint) (amount uint) (penalty uint))
  (let (
    (hist (default-to { entries: (list) } (map-get? payments { id: sid })))
    (entries (get entries hist))
  )
  (begin
    (map-set payments { id: sid }
      { entries: (unwrap-panic (as-max-len? (append entries { amount: amount, block: block-height, penalty: penalty }) u100)) }
    )
    true
  )
  )
)

(define-private (calc-penalty (balance uint) (rate uint))
  (/ (* balance rate) u10000)
)

;; public
(define-public (create-schedule (sid uint) (principal uint) (interest uint) (months uint) (penalty-rate uint))
  (begin
    (asserts! (> principal u0) ERR_INVALID_AMOUNT)
    (asserts! (> months u0) ERR_INVALID_AMOUNT)
    (asserts! (<= penalty-rate MAX_PENALTY_RATE) ERR_INVALID_AMOUNT)
    (let ((monthly (/ (+ principal interest) (max months u1))))
      (map-set schedules { id: sid }
        {
          owner: tx-sender,
          principal: principal,
          interest: interest,
          balance: (+ principal interest),
          monthly-due: (max monthly MIN_PAYMENT),
          last-paid-block: block-height,
          status: STATUS_ACTIVE,
          penalty-rate: (max penalty-rate LATE_PENALTY_RATE),
          months-remaining: months
        }
      )
      (map-set payments { id: sid } { entries: (list) })
      (ok sid)
    )
  )
)

(define-public (pay (sid uint) (amount uint))
  (let (
    (sch (unwrap! (map-get? schedules { id: sid }) ERR_SCHEDULE_NOT_FOUND))
    (owner (get owner sch))
    (balance (get balance sch))
    (due (get monthly-due sch))
    (status (get status sch))
  )
  (asserts! (is-eq tx-sender owner) ERR_UNAUTHORIZED)
  (asserts! (is-eq status STATUS_ACTIVE) ERR_ALREADY_DEFAULTED)
  (asserts! (> amount u0) ERR_INVALID_AMOUNT)
  (asserts! (>= amount (min due balance)) ERR_PAYMENT_TOO_SMALL)
  (asserts! (<= amount balance) ERR_PAYMENT_EXCEEDS_BALANCE)
  
  (let (
    (new-balance (- balance amount))
    (months-rem (get months-remaining sch))
    (new-months (if (> months-rem u0) (- months-rem u1) u0))
  )
  (begin
    (map-set schedules { id: sid }
      (merge sch { balance: new-balance, last-paid-block: block-height, months-remaining: new-months, status: (if (is-eq new-balance u0) STATUS_COMPLETED STATUS_ACTIVE) })
    )
    (append-payment sid amount u0)
    (var-set total-payments (+ (var-get total-payments) amount))
    (ok new-balance)
  ))
  )
)

(define-public (apply-late-penalty (sid uint))
  (let (
    (sch (unwrap! (map-get? schedules { id: sid }) ERR_SCHEDULE_NOT_FOUND))
    (status (get status sch))
    (balance (get balance sch))
    (penrate (get penalty-rate sch))
    (last (get last-paid-block sch))
  )
  (asserts! (is-eq status STATUS_ACTIVE) ERR_ALREADY_DEFAULTED)
  (asserts! (> (- block-height last) u0) ERR_NOT_LATE)
  (let ((penalty (calc-penalty balance penrate)))
    (map-set schedules { id: sid } (merge sch { balance: (+ balance penalty) }))
    (append-payment sid u0 penalty)
    (var-set total-penalties (+ (var-get total-penalties) penalty))
    (ok penalty)
  ))
)

(define-public (mark-default (sid uint))
  (let (
    (sch (unwrap! (map-get? schedules { id: sid }) ERR_SCHEDULE_NOT_FOUND))
  )
  (asserts! (is-eq tx-sender (get owner sch)) ERR_UNAUTHORIZED)
  (asserts! (is-eq (get status sch) STATUS_ACTIVE) ERR_ALREADY_DEFAULTED)
  (map-set schedules { id: sid } (merge sch { status: STATUS_DEFAULTED }))
  (ok true)
  )
)

;; read-only
(define-read-only (get-schedule (sid uint))
  (map-get? schedules { id: sid })
)

(define-read-only (get-payments (sid uint))
  (map-get? payments { id: sid })
)

(define-read-only (stats)
  {
    total-paid: (var-get total-payments),
    total-penalties: (var-get total-penalties)
  }
)

