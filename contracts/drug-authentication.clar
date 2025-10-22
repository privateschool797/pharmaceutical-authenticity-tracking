;; Drug Authentication Contract
;; Tracks pharmaceutical supply chain from manufacturer to consumer

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-BATCH-EXISTS (err u101))
(define-constant ERR-BATCH-NOT-FOUND (err u102))
(define-constant ERR-INVALID-TRANSFER (err u103))
(define-constant ERR-ALREADY-RECALLED (err u104))
(define-constant ERR-NOT-MANUFACTURER (err u105))
(define-constant ERR-COUNTERFEIT-FLAGGED (err u106))
(define-constant ERR-INVALID-ENTITY (err u107))
(define-constant ERR-EXPIRED-BATCH (err u108))

;; Entity types
(define-constant ENTITY-MANUFACTURER "manufacturer")
(define-constant ENTITY-DISTRIBUTOR "distributor")
(define-constant ENTITY-PHARMACY "pharmacy")
(define-constant ENTITY-HOSPITAL "hospital")

;; Batch status
(define-constant STATUS-ACTIVE "active")
(define-constant STATUS-RECALLED "recalled")
(define-constant STATUS-EXPIRED "expired")
(define-constant STATUS-COUNTERFEIT "counterfeit")

;; Data Variables
(define-data-var batch-counter uint u0)
(define-data-var transfer-counter uint u0)
(define-data-var verification-counter uint u0)
(define-data-var counterfeit-counter uint u0)

;; Data Maps

;; Drug batch records
(define-map drug-batches
  { batch-id: (string-ascii 64) }
  {
    manufacturer: principal,
    drug-name: (string-ascii 100),
    ndc-code: (string-ascii 20),
    manufacture-date: uint,
    expiry-date: uint,
    quantity: uint,
    current-holder: principal,
    status: (string-ascii 20),
    created-at: uint,
    metadata-hash: (string-ascii 64)
  }
)

;; Supply chain transfer records
(define-map transfers
  { transfer-id: uint }
  {
    batch-id: (string-ascii 64),
    from-entity: principal,
    to-entity: principal,
    quantity: uint,
    transfer-date: uint,
    location: (string-ascii 100),
    verified: bool
  }
)

;; Authorized supply chain entities
(define-map authorized-entities
  { entity: principal }
  {
    entity-type: (string-ascii 20),
    name: (string-ascii 100),
    license-number: (string-ascii 50),
    authorized: bool,
    authorized-at: uint
  }
)

;; Verification records (when someone checks authenticity)
(define-map verifications
  { verification-id: uint }
  {
    batch-id: (string-ascii 64),
    verified-by: principal,
    verified-at: uint,
    result: bool,
    location: (string-ascii 100)
  }
)

;; Counterfeit reports
(define-map counterfeit-reports
  { report-id: uint }
  {
    batch-id: (string-ascii 64),
    reported-by: principal,
    reported-at: uint,
    reason: (string-ascii 200),
    confirmed: bool
  }
)

;; Recall records
(define-map recalls
  { batch-id: (string-ascii 64) }
  {
    recalled-by: principal,
    recalled-at: uint,
    reason: (string-ascii 200),
    severity: (string-ascii 20)
  }
)

;; Batch transfer history (for complete provenance)
(define-map batch-history
  { batch-id: (string-ascii 64), sequence: uint }
  {
    holder: principal,
    timestamp: uint,
    event-type: (string-ascii 30)
  }
)

;; Track sequence for each batch's history
(define-map batch-sequence
  { batch-id: (string-ascii 64) }
  { current-sequence: uint }
)

;; Statistics
(define-map entity-stats
  { entity: principal }
  {
    batches-received: uint,
    batches-sent: uint,
    verifications-performed: uint
  }
)

;; Private Functions

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-authorized-entity (entity principal))
  (match (map-get? authorized-entities { entity: entity })
    entity-info (get authorized entity-info)
    false
  )
)

(define-private (is-manufacturer (entity principal))
  (match (map-get? authorized-entities { entity: entity })
    entity-info (and 
      (get authorized entity-info)
      (is-eq (get entity-type entity-info) ENTITY-MANUFACTURER)
    )
    false
  )
)

(define-private (add-to-history (batch-id (string-ascii 64)) (holder principal) (event-type (string-ascii 30)))
  (let
    (
      (current-seq (default-to u0 
        (get current-sequence (map-get? batch-sequence { batch-id: batch-id }))
      ))
      (next-seq (+ current-seq u1))
    )
    (map-set batch-sequence
      { batch-id: batch-id }
      { current-sequence: next-seq }
    )
    (map-set batch-history
      { batch-id: batch-id, sequence: next-seq }
      {
        holder: holder,
        timestamp: block-height,
        event-type: event-type
      }
    )
    next-seq
  )
)

;; Public Functions

;; Register a new drug batch (manufacturer only)
(define-public (register-batch
    (batch-id (string-ascii 64))
    (drug-name (string-ascii 100))
    (ndc-code (string-ascii 20))
    (manufacture-date uint)
    (expiry-date uint)
    (quantity uint)
    (metadata-hash (string-ascii 64))
  )
  (let
    (
      (existing-batch (map-get? drug-batches { batch-id: batch-id }))
    )
    (asserts! (is-none existing-batch) ERR-BATCH-EXISTS)
    (asserts! (is-manufacturer tx-sender) ERR-NOT-MANUFACTURER)
    (asserts! (> quantity u0) ERR-INVALID-TRANSFER)
    (var-set batch-counter (+ (var-get batch-counter) u1))
    (map-set drug-batches
      { batch-id: batch-id }
      {
        manufacturer: tx-sender,
        drug-name: drug-name,
        ndc-code: ndc-code,
        manufacture-date: manufacture-date,
        expiry-date: expiry-date,
        quantity: quantity,
        current-holder: tx-sender,
        status: STATUS-ACTIVE,
        created-at: block-height,
        metadata-hash: metadata-hash
      }
    )
    (add-to-history batch-id tx-sender "manufactured")
    (ok true)
  )
)

;; Transfer batch custody to another entity
(define-public (transfer-batch
    (batch-id (string-ascii 64))
    (to-entity principal)
    (quantity uint)
    (location (string-ascii 100))
  )
  (let
    (
      (batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
      (transfer-id (+ (var-get transfer-counter) u1))
      (from-stats (default-to
        { batches-received: u0, batches-sent: u0, verifications-performed: u0 }
        (map-get? entity-stats { entity: tx-sender })
      ))
      (to-stats (default-to
        { batches-received: u0, batches-sent: u0, verifications-performed: u0 }
        (map-get? entity-stats { entity: to-entity })
      ))
    )
    (asserts! (is-eq (get current-holder batch) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-authorized-entity to-entity) ERR-INVALID-ENTITY)
    (asserts! (is-eq (get status batch) STATUS-ACTIVE) ERR-INVALID-TRANSFER)
    (asserts! (> quantity u0) ERR-INVALID-TRANSFER)
    (var-set transfer-counter transfer-id)
    (map-set transfers
      { transfer-id: transfer-id }
      {
        batch-id: batch-id,
        from-entity: tx-sender,
        to-entity: to-entity,
        quantity: quantity,
        transfer-date: block-height,
        location: location,
        verified: true
      }
    )
    (map-set drug-batches
      { batch-id: batch-id }
      (merge batch { current-holder: to-entity })
    )
    (add-to-history batch-id to-entity "transferred")
    (map-set entity-stats
      { entity: tx-sender }
      (merge from-stats { batches-sent: (+ (get batches-sent from-stats) u1) })
    )
    (map-set entity-stats
      { entity: to-entity }
      (merge to-stats { batches-received: (+ (get batches-received to-stats) u1) })
    )
    (ok transfer-id)
  )
)

;; Verify batch authenticity
(define-public (verify-batch
    (batch-id (string-ascii 64))
    (location (string-ascii 100))
  )
  (let
    (
      (batch (map-get? drug-batches { batch-id: batch-id }))
      (verification-id (+ (var-get verification-counter) u1))
      (is-authentic (is-some batch))
      (stats (default-to
        { batches-received: u0, batches-sent: u0, verifications-performed: u0 }
        (map-get? entity-stats { entity: tx-sender })
      ))
    )
    (var-set verification-counter verification-id)
    (map-set verifications
      { verification-id: verification-id }
      {
        batch-id: batch-id,
        verified-by: tx-sender,
        verified-at: block-height,
        result: is-authentic,
        location: location
      }
    )
    (map-set entity-stats
      { entity: tx-sender }
      (merge stats { verifications-performed: (+ (get verifications-performed stats) u1) })
    )
    (ok is-authentic)
  )
)

;; Report counterfeit product
(define-public (report-counterfeit
    (batch-id (string-ascii 64))
    (reason (string-ascii 200))
  )
  (let
    (
      (report-id (+ (var-get counterfeit-counter) u1))
      (batch (map-get? drug-batches { batch-id: batch-id }))
    )
    (var-set counterfeit-counter report-id)
    (map-set counterfeit-reports
      { report-id: report-id }
      {
        batch-id: batch-id,
        reported-by: tx-sender,
        reported-at: block-height,
        reason: reason,
        confirmed: false
      }
    )
    (ok report-id)
  )
)

;; Confirm counterfeit (authorized entities only)
(define-public (confirm-counterfeit
    (batch-id (string-ascii 64))
    (report-id uint)
  )
  (let
    (
      (batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
      (report (unwrap! (map-get? counterfeit-reports { report-id: report-id }) ERR-BATCH-NOT-FOUND))
    )
    (asserts! (is-authorized-entity tx-sender) ERR-NOT-AUTHORIZED)
    (map-set counterfeit-reports
      { report-id: report-id }
      (merge report { confirmed: true })
    )
    (map-set drug-batches
      { batch-id: batch-id }
      (merge batch { status: STATUS-COUNTERFEIT })
    )
    (add-to-history batch-id tx-sender "counterfeit-confirmed")
    (ok true)
  )
)

;; Recall a batch
(define-public (recall-batch
    (batch-id (string-ascii 64))
    (reason (string-ascii 200))
    (severity (string-ascii 20))
  )
  (let
    (
      (batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) ERR-BATCH-NOT-FOUND))
    )
    (asserts! (or 
      (is-contract-owner)
      (is-eq tx-sender (get manufacturer batch))
    ) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status batch) STATUS-RECALLED)) ERR-ALREADY-RECALLED)
    (map-set recalls
      { batch-id: batch-id }
      {
        recalled-by: tx-sender,
        recalled-at: block-height,
        reason: reason,
        severity: severity
      }
    )
    (map-set drug-batches
      { batch-id: batch-id }
      (merge batch { status: STATUS-RECALLED })
    )
    (add-to-history batch-id tx-sender "recalled")
    (ok true)
  )
)

;; Authorize supply chain entity
(define-public (authorize-entity
    (entity principal)
    (entity-type (string-ascii 20))
    (name (string-ascii 100))
    (license-number (string-ascii 50))
  )
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-set authorized-entities
      { entity: entity }
      {
        entity-type: entity-type,
        name: name,
        license-number: license-number,
        authorized: true,
        authorized-at: block-height
      }
    )
    (ok true)
  )
)

;; Revoke entity authorization
(define-public (revoke-entity-authorization (entity principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-delete authorized-entities { entity: entity })
    (ok true)
  )
)

;; Read-only functions

;; Get batch details
(define-read-only (get-batch (batch-id (string-ascii 64)))
  (map-get? drug-batches { batch-id: batch-id })
)

;; Get transfer details
(define-read-only (get-transfer (transfer-id uint))
  (map-get? transfers { transfer-id: transfer-id })
)

;; Get entity info
(define-read-only (get-entity-info (entity principal))
  (map-get? authorized-entities { entity: entity })
)

;; Check if batch is authentic and active
(define-read-only (is-batch-authentic (batch-id (string-ascii 64)))
  (match (map-get? drug-batches { batch-id: batch-id })
    batch (ok (and
      (is-eq (get status batch) STATUS-ACTIVE)
      (< block-height (get expiry-date batch))
    ))
    (ok false)
  )
)

;; Get batch history entry
(define-read-only (get-history-entry (batch-id (string-ascii 64)) (sequence uint))
  (map-get? batch-history { batch-id: batch-id, sequence: sequence })
)

;; Get current sequence for batch
(define-read-only (get-batch-sequence (batch-id (string-ascii 64)))
  (map-get? batch-sequence { batch-id: batch-id })
)

;; Get recall information
(define-read-only (get-recall (batch-id (string-ascii 64)))
  (map-get? recalls { batch-id: batch-id })
)

;; Get counterfeit report
(define-read-only (get-counterfeit-report (report-id uint))
  (map-get? counterfeit-reports { report-id: report-id })
)

;; Get entity statistics
(define-read-only (get-entity-stats (entity principal))
  (map-get? entity-stats { entity: entity })
)

;; Get global statistics
(define-read-only (get-global-stats)
  (ok {
    total-batches: (var-get batch-counter),
    total-transfers: (var-get transfer-counter),
    total-verifications: (var-get verification-counter),
    total-counterfeit-reports: (var-get counterfeit-counter)
  })
)


;; title: drug-authentication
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

