;; False Alarm Reduction Program Contract
;; Implements programs to reduce unnecessary police responses

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-PROGRAM-NOT-FOUND (err u301))
(define-constant ERR-PARTICIPANT-NOT-FOUND (err u302))
(define-constant ERR-INVALID-INPUT (err u303))
(define-constant ERR-ALREADY-ENROLLED (err u304))
(define-constant ERR-INSUFFICIENT-PAYMENT (err u305))

;; Data Variables
(define-data-var program-counter uint u0)
(define-data-var participant-counter uint u0)
(define-data-var base-enrollment-fee uint u200000) ;; 0.2 STX
(define-data-var education-reward uint u100000) ;; 0.1 STX reward for completion

;; Data Maps
(define-map programs
  { program-id: uint }
  {
    program-name: (string-ascii 100),
    description: (string-ascii 500),
    duration-days: uint,
    max-participants: uint,
    current-participants: uint,
    enrollment-fee: uint,
    completion-reward: uint,
    start-date: uint,
    end-date: uint,
    status: (string-ascii 20)
  }
)

(define-map participants
  { participant-id: uint }
  {
    participant-principal: principal,
    program-id: uint,
    enrollment-date: uint,
    completion-date: (optional uint),
    false-alarms-before: uint,
    false-alarms-after: uint,
    education-modules-completed: uint,
    total-education-modules: uint,
    status: (string-ascii 20)
  }
)

(define-map user-programs
  { user: principal }
  { program-ids: (list 10 uint) }
)

(define-map education-modules
  { module-id: uint }
  {
    module-name: (string-ascii 100),
    content-hash: (string-ascii 64),
    duration-minutes: uint,
    required-score: uint
  }
)

(define-data-var module-counter uint u0)

;; Public Functions

;; Create a new false alarm reduction program
(define-public (create-program
  (program-name (string-ascii 100))
  (description (string-ascii 500))
  (duration-days uint)
  (max-participants uint))
  (let
    (
      (program-id (+ (var-get program-counter) u1))
      (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
      (end-time (+ current-time (* duration-days u86400))) ;; days to seconds
    )
    ;; Only contract owner can create programs
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)

    ;; Validate input
    (asserts! (> (len program-name) u0) ERR-INVALID-INPUT)
    (asserts! (> duration-days u0) ERR-INVALID-INPUT)
    (asserts! (> max-participants u0) ERR-INVALID-INPUT)

    ;; Create program
    (map-set programs
      { program-id: program-id }
      {
        program-name: program-name,
        description: description,
        duration-days: duration-days,
        max-participants: max-participants,
        current-participants: u0,
        enrollment-fee: (var-get base-enrollment-fee),
        completion-reward: (var-get education-reward),
        start-date: current-time,
        end-date: end-time,
        status: "active"
      }
    )

    ;; Update counter
    (var-set program-counter program-id)

    (ok program-id)
  )
)

;; Enroll in a false alarm reduction program
(define-public (enroll-in-program
  (program-id uint)
  (false-alarms-before uint))
  (let
    (
      (program-data (unwrap! (map-get? programs { program-id: program-id }) ERR-PROGRAM-NOT-FOUND))
      (participant-id (+ (var-get participant-counter) u1))
      (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
      (enrollment-fee (get enrollment-fee program-data))
    )
    ;; Check program is active and has space
    (asserts! (is-eq (get status program-data) "active") ERR-INVALID-INPUT)
    (asserts! (< (get current-participants program-data) (get max-participants program-data)) ERR-INVALID-INPUT)
    (asserts! (> (get end-date program-data) current-time) ERR-INVALID-INPUT)

    ;; Check user not already enrolled
    (let
      (
        (user-programs-list (default-to (list) (get program-ids (map-get? user-programs { user: tx-sender }))))
      )
      (asserts! (is-none (index-of user-programs-list program-id)) ERR-ALREADY-ENROLLED)
    )

    ;; Transfer enrollment fee
    (try! (stx-transfer? enrollment-fee tx-sender (as-contract tx-sender)))

    ;; Create participant record
    (map-set participants
      { participant-id: participant-id }
      {
        participant-principal: tx-sender,
        program-id: program-id,
        enrollment-date: current-time,
        completion-date: none,
        false-alarms-before: false-alarms-before,
        false-alarms-after: u0,
        education-modules-completed: u0,
        total-education-modules: u5, ;; Default 5 modules
        status: "enrolled"
      }
    )

    ;; Update program participant count
    (map-set programs
      { program-id: program-id }
      (merge program-data {
        current-participants: (+ (get current-participants program-data) u1)
      })
    )

    ;; Update user programs list
    (let
      (
        (current-programs (default-to (list) (get program-ids (map-get? user-programs { user: tx-sender }))))
        (updated-programs (unwrap-panic (as-max-len? (append current-programs program-id) u10)))
      )
      (map-set user-programs
        { user: tx-sender }
        { program-ids: updated-programs }
      )
    )

    ;; Update counter
    (var-set participant-counter participant-id)

    (ok participant-id)
  )
)

;; Complete an education module
(define-public (complete-education-module
  (participant-id uint)
  (module-id uint)
  (score uint))
  (let
    (
      (participant-data (unwrap! (map-get? participants { participant-id: participant-id }) ERR-PARTICIPANT-NOT-FOUND))
      (module-data (unwrap! (map-get? education-modules { module-id: module-id }) ERR-INVALID-INPUT))
      (required-score (get required-score module-data))
    )
    ;; Check authorization
    (asserts! (is-eq tx-sender (get participant-principal participant-data)) ERR-NOT-AUTHORIZED)

    ;; Check participant is enrolled
    (asserts! (is-eq (get status participant-data) "enrolled") ERR-INVALID-INPUT)

    ;; Check score meets requirement
    (asserts! (>= score required-score) ERR-INVALID-INPUT)

    ;; Update participant progress
    (let
      (
        (new-completed (+ (get education-modules-completed participant-data) u1))
        (total-modules (get total-education-modules participant-data))
      )
      (map-set participants
        { participant-id: participant-id }
        (merge participant-data {
          education-modules-completed: new-completed,
          status: (if (>= new-completed total-modules) "completed" "enrolled")
        })
      )

      ;; If program completed, award completion reward
      (if (>= new-completed total-modules)
        (let
          (
            (program-data (unwrap-panic (map-get? programs { program-id: (get program-id participant-data) })))
            (reward-amount (get completion-reward program-data))
            (current-time (unwrap-panic (get-block-info? time (- block-height u1))))
          )
          (map-set participants
            { participant-id: participant-id }
            (merge participant-data {
              education-modules-completed: new-completed,
              completion-date: (some current-time),
              status: "completed"
            })
          )
          (as-contract (stx-transfer? reward-amount tx-sender (get participant-principal participant-data)))
        )
        (ok true)
      )
    )
  )
)

;; Update false alarm count after program
(define-public (update-false-alarm-count
  (participant-id uint)
  (false-alarms-after uint))
  (let
    (
      (participant-data (unwrap! (map-get? participants { participant-id: participant-id }) ERR-PARTICIPANT-NOT-FOUND))
    )
    ;; Only contract owner can update counts
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)

    ;; Update participant record
    (map-set participants
      { participant-id: participant-id }
      (merge participant-data { false-alarms-after: false-alarms-after })
    )

    (ok true)
  )
)

;; Create education module
(define-public (create-education-module
  (module-name (string-ascii 100))
  (content-hash (string-ascii 64))
  (duration-minutes uint)
  (required-score uint))
  (let
    (
      (module-id (+ (var-get module-counter) u1))
    )
    ;; Only contract owner can create modules
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)

    ;; Validate input
    (asserts! (> (len module-name) u0) ERR-INVALID-INPUT)
    (asserts! (> duration-minutes u0) ERR-INVALID-INPUT)
    (asserts! (<= required-score u100) ERR-INVALID-INPUT)

    ;; Create module
    (map-set education-modules
      { module-id: module-id }
      {
        module-name: module-name,
        content-hash: content-hash,
        duration-minutes: duration-minutes,
        required-score: required-score
      }
    )

    ;; Update counter
    (var-set module-counter module-id)

    (ok module-id)
  )
)

;; Read-only Functions

;; Get program details
(define-read-only (get-program (program-id uint))
  (map-get? programs { program-id: program-id })
)

;; Get participant details
(define-read-only (get-participant (participant-id uint))
  (map-get? participants { participant-id: participant-id })
)

;; Get user's programs
(define-read-only (get-user-programs (user principal))
  (map-get? user-programs { user: user })
)

;; Get education module
(define-read-only (get-education-module (module-id uint))
  (map-get? education-modules { module-id: module-id })
)

;; Calculate program effectiveness
(define-read-only (calculate-program-effectiveness (program-id uint))
  (let
    (
      (program-data (map-get? programs { program-id: program-id }))
    )
    (match program-data
      program-info
        (let
          (
            ;; This would need to iterate through participants
            ;; For simplicity, returning a placeholder calculation
            (effectiveness-score u75) ;; Placeholder
          )
          (some effectiveness-score)
        )
      none
    )
  )
)

;; Get current counters
(define-read-only (get-counters)
  {
    program-counter: (var-get program-counter),
    participant-counter: (var-get participant-counter),
    module-counter: (var-get module-counter)
  }
)

;; Administrative Functions

;; Update enrollment fee
(define-public (update-enrollment-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set base-enrollment-fee new-fee)
    (ok true)
  )
)

;; Update education reward
(define-public (update-education-reward (new-reward uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set education-reward new-reward)
    (ok true)
  )
)
