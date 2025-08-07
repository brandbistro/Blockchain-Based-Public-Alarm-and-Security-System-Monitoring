;; Security Alarm Permit Management Contract
;; Manages permits for burglar alarms and tracks false alarm fees

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-PERMIT-NOT-FOUND (err u101))
(define-constant ERR-PERMIT-EXPIRED (err u102))
(define-constant ERR-INSUFFICIENT-PAYMENT (err u103))
(define-constant ERR-INVALID-INPUT (err u104))
(define-constant ERR-PERMIT-ALREADY-EXISTS (err u105))

;; Data Variables
(define-data-var permit-counter uint u0)
(define-data-var base-permit-fee uint u1000000) ;; 1 STX in microSTX
(define-data-var false-alarm-fee uint u500000) ;; 0.5 STX per false alarm
(define-data-var permit-duration uint u31536000) ;; 1 year in seconds

;; Data Maps
(define-map permits
  { permit-id: uint }
  {
    property-address: (string-ascii 200),
    owner-principal: principal,
    owner-name: (string-ascii 100),
    phone-number: (string-ascii 20),
    system-type: (string-ascii 50),
    installation-date: uint,
    expiration-date: uint,
    false-alarm-count: uint,
    fee-balance: uint,
    status: (string-ascii 20)
  }
)

(define-map property-permits
  { property-address: (string-ascii 200) }
  { permit-id: uint }
)

(define-map owner-permits
  { owner: principal }
  { permit-ids: (list 50 uint) }
)

;; Public Functions

;; Apply for a new alarm permit
(define-public (apply-for-permit
  (property-address (string-ascii 200))
  (owner-name (string-ascii 100))
  (phone-number (string-ascii 20))
  (system-type (string-ascii 50)))
  (let
    (
      (permit-id (+ (var-get permit-counter) u1))
      (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
      (expiration-time (+ current-time (var-get permit-duration)))
      (required-fee (var-get base-permit-fee))
    )
    ;; Check if property already has a permit
    (asserts! (is-none (map-get? property-permits { property-address: property-address })) ERR-PERMIT-ALREADY-EXISTS)

    ;; Validate input
    (asserts! (> (len property-address) u0) ERR-INVALID-INPUT)
    (asserts! (> (len owner-name) u0) ERR-INVALID-INPUT)
    (asserts! (> (len phone-number) u0) ERR-INVALID-INPUT)
    (asserts! (> (len system-type) u0) ERR-INVALID-INPUT)

    ;; Transfer fee to contract
    (try! (stx-transfer? required-fee tx-sender (as-contract tx-sender)))

    ;; Create permit record
    (map-set permits
      { permit-id: permit-id }
      {
        property-address: property-address,
        owner-principal: tx-sender,
        owner-name: owner-name,
        phone-number: phone-number,
        system-type: system-type,
        installation-date: current-time,
        expiration-date: expiration-time,
        false-alarm-count: u0,
        fee-balance: u0,
        status: "active"
      }
    )

    ;; Map property to permit
    (map-set property-permits
      { property-address: property-address }
      { permit-id: permit-id }
    )

    ;; Update owner permits list
    (let
      (
        (current-permits (default-to (list) (get permit-ids (map-get? owner-permits { owner: tx-sender }))))
        (updated-permits (unwrap-panic (as-max-len? (append current-permits permit-id) u50)))
      )
      (map-set owner-permits
        { owner: tx-sender }
        { permit-ids: updated-permits }
      )
    )

    ;; Update counter
    (var-set permit-counter permit-id)

    (ok permit-id)
  )
)

;; Renew an existing permit
(define-public (renew-permit (permit-id uint))
  (let
    (
      (permit-data (unwrap! (map-get? permits { permit-id: permit-id }) ERR-PERMIT-NOT-FOUND))
      (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
      (new-expiration (+ current-time (var-get permit-duration)))
      (required-fee (var-get base-permit-fee))
    )
    ;; Check authorization
    (asserts! (is-eq tx-sender (get owner-principal permit-data)) ERR-NOT-AUTHORIZED)

    ;; Transfer renewal fee
    (try! (stx-transfer? required-fee tx-sender (as-contract tx-sender)))

    ;; Update permit
    (map-set permits
      { permit-id: permit-id }
      (merge permit-data {
        expiration-date: new-expiration,
        status: "active"
      })
    )

    (ok true)
  )
)

;; Record a false alarm incident
(define-public (record-false-alarm (permit-id uint))
  (let
    (
      (permit-data (unwrap! (map-get? permits { permit-id: permit-id }) ERR-PERMIT-NOT-FOUND))
      (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
      (false-alarm-penalty (var-get false-alarm-fee))
      (new-count (+ (get false-alarm-count permit-data) u1))
      (new-balance (+ (get fee-balance permit-data) false-alarm-penalty))
    )
    ;; Check if permit is active and not expired
    (asserts! (is-eq (get status permit-data) "active") ERR-PERMIT-EXPIRED)
    (asserts! (> (get expiration-date permit-data) current-time) ERR-PERMIT-EXPIRED)

    ;; Update permit with false alarm
    (map-set permits
      { permit-id: permit-id }
      (merge permit-data {
        false-alarm-count: new-count,
        fee-balance: new-balance
      })
    )

    (ok new-count)
  )
)

;; Pay outstanding false alarm fees
(define-public (pay-false-alarm-fees (permit-id uint))
  (let
    (
      (permit-data (unwrap! (map-get? permits { permit-id: permit-id }) ERR-PERMIT-NOT-FOUND))
      (outstanding-balance (get fee-balance permit-data))
    )
    ;; Check authorization
    (asserts! (is-eq tx-sender (get owner-principal permit-data)) ERR-NOT-AUTHORIZED)

    ;; Check if there are fees to pay
    (asserts! (> outstanding-balance u0) ERR-INVALID-INPUT)

    ;; Transfer payment
    (try! (stx-transfer? outstanding-balance tx-sender (as-contract tx-sender)))

    ;; Clear balance
    (map-set permits
      { permit-id: permit-id }
      (merge permit-data { fee-balance: u0 })
    )

    (ok outstanding-balance)
  )
)

;; Suspend a permit for non-compliance
(define-public (suspend-permit (permit-id uint))
  (let
    (
      (permit-data (unwrap! (map-get? permits { permit-id: permit-id }) ERR-PERMIT-NOT-FOUND))
    )
    ;; Only contract owner can suspend
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)

    ;; Update status
    (map-set permits
      { permit-id: permit-id }
      (merge permit-data { status: "suspended" })
    )

    (ok true)
  )
)

;; Read-only Functions

;; Get permit details
(define-read-only (get-permit (permit-id uint))
  (map-get? permits { permit-id: permit-id })
)

;; Get permit by property address
(define-read-only (get-permit-by-property (property-address (string-ascii 200)))
  (match (map-get? property-permits { property-address: property-address })
    permit-ref (map-get? permits { permit-id: (get permit-id permit-ref) })
    none
  )
)

;; Get permits owned by a principal
(define-read-only (get-owner-permits (owner principal))
  (map-get? owner-permits { owner: owner })
)

;; Check if permit is valid and active
(define-read-only (is-permit-valid (permit-id uint))
  (match (map-get? permits { permit-id: permit-id })
    permit-data
      (let
        (
          (current-time (default-to u0 (get-block-info? time (- block-height u1))))
        )
        (and
          (is-eq (get status permit-data) "active")
          (> (get expiration-date permit-data) current-time)
        )
      )
    false
  )
)

;; Get current permit counter
(define-read-only (get-permit-counter)
  (var-get permit-counter)
)

;; Get system parameters
(define-read-only (get-system-parameters)
  {
    base-permit-fee: (var-get base-permit-fee),
    false-alarm-fee: (var-get false-alarm-fee),
    permit-duration: (var-get permit-duration)
  }
)

;; Administrative Functions

;; Update base permit fee
(define-public (update-permit-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> new-fee u0) ERR-INVALID-INPUT)
    (var-set base-permit-fee new-fee)
    (ok true)
  )
)

;; Update false alarm fee
(define-public (update-false-alarm-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> new-fee u0) ERR-INVALID-INPUT)
    (var-set false-alarm-fee new-fee)
    (ok true)
  )
)
