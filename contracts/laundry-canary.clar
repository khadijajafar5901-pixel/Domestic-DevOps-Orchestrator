;; title: laundry-canary
;; version: 1.0.0
;; summary: Canary release pattern for laundry operations
;; description: Tests color bleeding on a small percentage (1%) of socks before full load deployment
;;              with progressive rollout and automatic rollback on failure

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-batch (err u201))
(define-constant err-color-bleed (err u202))
(define-constant err-no-canary (err u203))
(define-constant err-canary-failed (err u204))
(define-constant err-invalid-percentage (err u205))
(define-constant err-batch-too-small (err u206))

(define-constant canary-percentage u1)
(define-constant max-batch-size u1000)
(define-constant min-batch-size u10)
(define-constant color-bleed-threshold u5)

;; data vars
(define-data-var active-deployment-id uint u0)
(define-data-var total-socks-processed uint u0)
(define-data-var total-color-bleeds uint u0)
(define-data-var canary-active bool false)
(define-data-var auto-rollback-enabled bool true)

;; data maps
(define-map deployment-state
  { deployment-id: uint }
  {
    total-socks: uint,
    canary-socks: uint,
    deployed-socks: uint,
    color-bleeds: uint,
    stage: (string-ascii 20),
    deployer: principal,
    start-block: uint,
    is-complete: bool
  }
)

(define-map sock-batch
  { batch-id: uint }
  {
    deployment-id: uint,
    sock-count: uint,
    color-code: (string-ascii 10),
    is-canary: bool,
    bleed-detected: bool,
    wash-cycle: uint
  }
)

(define-map user-deployment-stats
  { user: principal }
  {
    total-deployments: uint,
    successful-deployments: uint,
    total-socks: uint,
    color-bleeds-caused: uint
  }
)

(define-map color-safety-record
  { color: (string-ascii 10) }
  {
    total-washes: uint,
    bleed-count: uint,
    safety-score: uint
  }
)

;; private functions
(define-private (calculate-canary-size (total uint))
  (let
    (
      (calculated (/ (* total canary-percentage) u100))
    )
    (if (> calculated u0) calculated u1)
  )
)

(define-private (is-color-safe (bleeds uint) (total uint))
  (<= (* bleeds u100) (* total color-bleed-threshold))
)

(define-private (update-user-deployment-stats (user principal) (socks uint) (success bool) (bleeds uint))
  (let
    (
      (current-stats (default-to
        { total-deployments: u0, successful-deployments: u0, total-socks: u0, color-bleeds-caused: u0 }
        (map-get? user-deployment-stats { user: user })
      ))
    )
    (map-set user-deployment-stats
      { user: user }
      {
        total-deployments: (+ (get total-deployments current-stats) u1),
        successful-deployments: (if success
          (+ (get successful-deployments current-stats) u1)
          (get successful-deployments current-stats)
        ),
        total-socks: (+ (get total-socks current-stats) socks),
        color-bleeds-caused: (+ (get color-bleeds-caused current-stats) bleeds)
      }
    )
  )
)

(define-private (update-color-safety (color (string-ascii 10)) (bleed-detected bool))
  (let
    (
      (current-record (default-to
        { total-washes: u0, bleed-count: u0, safety-score: u100 }
        (map-get? color-safety-record { color: color })
      ))
      (new-bleeds (if bleed-detected
        (+ (get bleed-count current-record) u1)
        (get bleed-count current-record)
      ))
      (new-total (+ (get total-washes current-record) u1))
      (new-score (- u100 (/ (* new-bleeds u100) new-total)))
    )
    (map-set color-safety-record
      { color: color }
      {
        total-washes: new-total,
        bleed-count: new-bleeds,
        safety-score: new-score
      }
    )
  )
)

;; public functions
(define-public (deploy-sock-batch (total-socks uint) (color (string-ascii 10)))
  (let
    (
      (deployment-id (var-get active-deployment-id))
      (canary-size (calculate-canary-size total-socks))
    )
    (asserts! (>= total-socks min-batch-size) err-batch-too-small)
    (asserts! (<= total-socks max-batch-size) err-invalid-batch)
    (asserts! (not (var-get canary-active)) err-no-canary)
    
    (map-set deployment-state
      { deployment-id: deployment-id }
      {
        total-socks: total-socks,
        canary-socks: canary-size,
        deployed-socks: u0,
        color-bleeds: u0,
        stage: "canary",
        deployer: tx-sender,
        start-block: stacks-block-height,
        is-complete: false
      }
    )
    
    (map-set sock-batch
      { batch-id: deployment-id }
      {
        deployment-id: deployment-id,
        sock-count: canary-size,
        color-code: color,
        is-canary: true,
        bleed-detected: false,
        wash-cycle: stacks-block-height
      }
    )
    
    (var-set canary-active true)
    (var-set active-deployment-id (+ deployment-id u1))
    
    (ok { deployment-id: deployment-id, canary-size: canary-size })
  )
)

(define-public (check-color-bleed (deployment-id uint) (bleeds-detected uint))
  (let
    (
      (deployment (unwrap! (map-get? deployment-state { deployment-id: deployment-id }) err-no-canary))
      (batch (unwrap! (map-get? sock-batch { batch-id: deployment-id }) err-no-canary))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get stage deployment) "canary") err-no-canary)
    
    (map-set deployment-state
      { deployment-id: deployment-id }
      (merge deployment {
        color-bleeds: bleeds-detected
      })
    )
    
    (map-set sock-batch
      { batch-id: deployment-id }
      (merge batch {
        bleed-detected: (> bleeds-detected u0)
      })
    )
    
    (update-color-safety (get color-code batch) (> bleeds-detected u0))
    
    (ok (is-color-safe bleeds-detected (get canary-socks deployment)))
  )
)

(define-public (promote-full-deployment (deployment-id uint))
  (let
    (
      (deployment (unwrap! (map-get? deployment-state { deployment-id: deployment-id }) err-no-canary))
      (batch (unwrap! (map-get? sock-batch { batch-id: deployment-id }) err-no-canary))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get stage deployment) "canary") err-no-canary)
    (asserts! (is-color-safe (get color-bleeds deployment) (get canary-socks deployment)) err-color-bleed)
    
    (let
      (
        (remaining-socks (- (get total-socks deployment) (get canary-socks deployment)))
      )
      (map-set deployment-state
        { deployment-id: deployment-id }
        (merge deployment {
          deployed-socks: (get total-socks deployment),
          stage: "complete",
          is-complete: true
        })
      )
      
      (var-set total-socks-processed (+ (var-get total-socks-processed) (get total-socks deployment)))
      (var-set canary-active false)
      (update-user-deployment-stats (get deployer deployment) (get total-socks deployment) true (get color-bleeds deployment))
      
      (ok { deployed: (get total-socks deployment), bleeds: (get color-bleeds deployment) })
    )
  )
)

(define-public (rollback-canary (deployment-id uint))
  (let
    (
      (deployment (unwrap! (map-get? deployment-state { deployment-id: deployment-id }) err-no-canary))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (var-get canary-active) err-no-canary)
    
    (map-set deployment-state
      { deployment-id: deployment-id }
      (merge deployment {
        stage: "rolled-back",
        is-complete: true
      })
    )
    
    (var-set canary-active false)
    (var-set total-color-bleeds (+ (var-get total-color-bleeds) (get color-bleeds deployment)))
    (update-user-deployment-stats (get deployer deployment) u0 false (get color-bleeds deployment))
    
    (ok true)
  )
)

(define-public (toggle-auto-rollback)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set auto-rollback-enabled (not (var-get auto-rollback-enabled)))
    (ok (var-get auto-rollback-enabled))
  )
)

;; read only functions
(define-read-only (get-deployment-status (deployment-id uint))
  (ok (map-get? deployment-state { deployment-id: deployment-id }))
)

(define-read-only (get-batch-info (batch-id uint))
  (ok (map-get? sock-batch { batch-id: batch-id }))
)

(define-read-only (get-user-stats (user principal))
  (ok (map-get? user-deployment-stats { user: user }))
)

(define-read-only (get-color-safety (color (string-ascii 10)))
  (ok (map-get? color-safety-record { color: color }))
)

(define-read-only (is-canary-active)
  (ok (var-get canary-active))
)

(define-read-only (get-total-socks-processed)
  (ok (var-get total-socks-processed))
)

(define-read-only (get-total-color-bleeds)
  (ok (var-get total-color-bleeds))
)

(define-read-only (get-contract-stats)
  (ok {
    total-socks: (var-get total-socks-processed),
    total-bleeds: (var-get total-color-bleeds),
    canary-active: (var-get canary-active),
    auto-rollback: (var-get auto-rollback-enabled),
    active-deployment: (var-get active-deployment-id)
  })
)

