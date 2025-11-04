;; title: dishwasher-bluegreen
;; version: 1.0.0
;; summary: Blue-green deployment strategy for dishwashing operations
;; description: Manages plate deployments across two sink environments (sink-v1 and sink-v2)
;;              with zero-downtime transitions and rollback capabilities

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-sink (err u101))
(define-constant err-no-plates (err u102))
(define-constant err-sink-full (err u103))
(define-constant err-already-active (err u104))
(define-constant err-no-deployment (err u105))
(define-constant err-invalid-amount (err u106))

(define-constant sink-v1 u1)
(define-constant sink-v2 u2)
(define-constant max-sink-capacity u100)

;; data vars
(define-data-var active-sink uint u1)
(define-data-var total-deployments uint u0)
(define-data-var total-plates-processed uint u0)
(define-data-var emergency-mode bool false)

;; data maps
(define-map sink-state
  { sink-id: uint }
  {
    plate-count: uint,
    is-clean: bool,
    last-deployment: uint,
    deployment-count: uint,
    failed-cycles: uint
  }
)

(define-map deployment-history
  { deployment-id: uint }
  {
    sink-id: uint,
    plate-count: uint,
    deployer: principal,
    block-height: uint,
    success: bool
  }
)

(define-map user-stats
  { user: principal }
  {
    total-deployments: uint,
    total-plates: uint,
    successful-cycles: uint
  }
)

;; private functions
(define-private (initialize-sink (sink-id uint))
  (map-set sink-state
    { sink-id: sink-id }
    {
      plate-count: u0,
      is-clean: true,
      last-deployment: u0,
      deployment-count: u0,
      failed-cycles: u0
    }
  )
)

(define-private (update-user-stats (user principal) (plates uint) (success bool))
  (let
    (
      (current-stats (default-to
        { total-deployments: u0, total-plates: u0, successful-cycles: u0 }
        (map-get? user-stats { user: user })
      ))
    )
    (map-set user-stats
      { user: user }
      {
        total-deployments: (+ (get total-deployments current-stats) u1),
        total-plates: (+ (get total-plates current-stats) plates),
        successful-cycles: (if success
          (+ (get successful-cycles current-stats) u1)
          (get successful-cycles current-stats)
        )
      }
    )
  )
)

(define-private (record-deployment (sink-id uint) (plates uint) (success bool))
  (let
    (
      (deployment-id (var-get total-deployments))
    )
    (map-set deployment-history
      { deployment-id: deployment-id }
      {
        sink-id: sink-id,
        plate-count: plates,
        deployer: tx-sender,
        block-height: stacks-block-height,
        success: success
      }
    )
    (var-set total-deployments (+ deployment-id u1))
  )
)

;; public functions
(define-public (deploy-plates (sink-id uint) (plate-count uint))
  (let
    (
      (current-sink (unwrap! (map-get? sink-state { sink-id: sink-id }) err-invalid-sink))
      (current-plates (get plate-count current-sink))
    )
    (asserts! (or (is-eq sink-id sink-v1) (is-eq sink-id sink-v2)) err-invalid-sink)
    (asserts! (> plate-count u0) err-invalid-amount)
    (asserts! (<= (+ current-plates plate-count) max-sink-capacity) err-sink-full)
    
    (map-set sink-state
      { sink-id: sink-id }
      (merge current-sink {
        plate-count: (+ current-plates plate-count),
        last-deployment: stacks-block-height,
        deployment-count: (+ (get deployment-count current-sink) u1)
      })
    )
    
    (var-set total-plates-processed (+ (var-get total-plates-processed) plate-count))
    (update-user-stats tx-sender plate-count true)
    (record-deployment sink-id plate-count true)
    
    (ok { sink-id: sink-id, new-count: (+ current-plates plate-count) })
  )
)

(define-public (switch-active-sink)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (var-get emergency-mode)) err-no-deployment)
    
    (let
      (
        (current-active (var-get active-sink))
        (new-active (if (is-eq current-active sink-v1) sink-v2 sink-v1))
      )
      (var-set active-sink new-active)
      (ok { old-sink: current-active, new-sink: new-active })
    )
  )
)

(define-public (clean-sink (sink-id uint))
  (let
    (
      (current-sink (unwrap! (map-get? sink-state { sink-id: sink-id }) err-invalid-sink))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (or (is-eq sink-id sink-v1) (is-eq sink-id sink-v2)) err-invalid-sink)
    (asserts! (> (get plate-count current-sink) u0) err-no-plates)
    
    (map-set sink-state
      { sink-id: sink-id }
      (merge current-sink {
        plate-count: u0,
        is-clean: true
      })
    )
    
    (ok true)
  )
)

(define-public (rollback-deployment)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (let
      (
        (current-active (var-get active-sink))
        (previous-active (if (is-eq current-active sink-v1) sink-v2 sink-v1))
      )
      (var-set active-sink previous-active)
      (ok { rolled-back-to: previous-active })
    )
  )
)

(define-public (toggle-emergency-mode)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-mode (not (var-get emergency-mode)))
    (ok (var-get emergency-mode))
  )
)

(define-public (mark-sink-failed (sink-id uint))
  (let
    (
      (current-sink (unwrap! (map-get? sink-state { sink-id: sink-id }) err-invalid-sink))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set sink-state
      { sink-id: sink-id }
      (merge current-sink {
        failed-cycles: (+ (get failed-cycles current-sink) u1),
        is-clean: false
      })
    )
    
    (ok true)
  )
)

;; read only functions
(define-read-only (get-active-sink)
  (ok (var-get active-sink))
)

(define-read-only (get-sink-info (sink-id uint))
  (ok (map-get? sink-state { sink-id: sink-id }))
)

(define-read-only (get-deployment-info (deployment-id uint))
  (ok (map-get? deployment-history { deployment-id: deployment-id }))
)

(define-read-only (get-user-statistics (user principal))
  (ok (map-get? user-stats { user: user }))
)

(define-read-only (get-total-deployments)
  (ok (var-get total-deployments))
)

(define-read-only (get-total-plates-processed)
  (ok (var-get total-plates-processed))
)

(define-read-only (is-emergency-mode)
  (ok (var-get emergency-mode))
)

(define-read-only (get-contract-stats)
  (ok {
    active-sink: (var-get active-sink),
    total-deployments: (var-get total-deployments),
    total-plates: (var-get total-plates-processed),
    emergency-mode: (var-get emergency-mode)
  })
)

;; initialization
(begin
  (initialize-sink sink-v1)
  (initialize-sink sink-v2)
)

