;; ArtFund - Blockchain Art Patronage System
;; A decentralized platform for collective art funding and ownership

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-input (err u105))
(define-constant err-project-completed (err u106))
(define-constant err-project-not-funded (err u107))
(define-constant err-milestone-not-ready (err u108))
(define-constant err-voting-period-ended (err u109))
(define-constant err-already-voted (err u110))

;; Data Variables
(define-data-var next-project-id uint u1)
(define-data-var platform-fee-rate uint u250) ;; 2.5% in basis points
(define-data-var min-funding-amount uint u1000000) ;; 1 STX minimum
(define-data-var max-individual-contribution-rate uint u5000) ;; 50% max individual contribution
(define-data-var voting-period uint u144) ;; 1 day in blocks
(define-data-var emergency-pause bool false)

;; Data Maps
(define-map projects
  { project-id: uint }
  {
    artist: principal,
    title: (string-ascii 64),
    description: (string-ascii 256),
    funding-goal: uint,
    max-funding: uint,
    current-funding: uint,
    deadline-block: uint,
    milestones-total: uint,
    milestones-completed: uint,
    is-active: bool,
    is-funded: bool,
    created-at: uint
  }
)

(define-map contributions
  { project-id: uint, patron: principal }
  {
    amount: uint,
    ownership-percentage: uint,
    contributed-at: uint,
    can-withdraw: bool
  }
)

(define-map milestones
  { project-id: uint, milestone-id: uint }
  {
    description: (string-ascii 128),
    funding-release: uint,
    is-completed: bool,
    completion-votes: uint,
    total-voting-power: uint,
    voting-deadline: uint,
    completed-at: uint
  }
)

(define-map milestone-votes
  { project-id: uint, milestone-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    voted-at: uint
  }
)

(define-map patron-stats
  { patron: principal }
  {
    total-contributed: uint,
    projects-supported: uint,
    reputation-score: uint,
    last-activity: uint
  }
)

(define-map artist-stats
  { artist: principal }
  {
    projects-created: uint,
    total-funded: uint,
    success-rate: uint,
    reputation-score: uint
  }
)

;; Public Functions

;; Submit new artwork for funding
(define-public (submit-artwork 
  (title (string-ascii 64))
  (description (string-ascii 256))
  (funding-goal uint)
  (max-funding uint)
  (deadline-blocks uint)
  (milestones-count uint)
)
  (let (
    (project-id (var-get next-project-id))
    (deadline (+ stacks-block-height deadline-blocks))
  )
    (asserts! (not (var-get emergency-pause)) err-unauthorized)
    (asserts! (>= funding-goal (var-get min-funding-amount)) err-invalid-input)
    (asserts! (>= max-funding funding-goal) err-invalid-input)
    (asserts! (> milestones-count u0) err-invalid-input)
    (asserts! (> deadline-blocks u144) err-invalid-input) ;; At least 1 day
    
    ;; Create project
    (map-set projects
      { project-id: project-id }
      {
        artist: tx-sender,
        title: title,
        description: description,
        funding-goal: funding-goal,
        max-funding: max-funding,
        current-funding: u0,
        deadline-block: deadline,
        milestones-total: milestones-count,
        milestones-completed: u0,
        is-active: true,
        is-funded: false,
        created-at: stacks-block-height
      }
    )
    
    ;; Update artist stats
    (update-artist-stats tx-sender u1 u0)
    
    ;; Increment project counter
    (var-set next-project-id (+ project-id u1))
    
    (ok project-id)
  )
)

;; Contribute to a project
(define-public (contribute-to-project (project-id uint) (amount uint))
  (let (
    (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    (current-contribution (default-to { amount: u0, ownership-percentage: u0, contributed-at: u0, can-withdraw: true } 
      (map-get? contributions { project-id: project-id, patron: tx-sender })))
    (new-total (+ (get current-funding project) amount))
    (max-individual (/ (* (get max-funding project) (var-get max-individual-contribution-rate)) u10000))
    (new-patron-total (+ (get amount current-contribution) amount))
  )
    (asserts! (not (var-get emergency-pause)) err-unauthorized)
    (asserts! (get is-active project) err-project-completed)
    (asserts! (<= stacks-block-height (get deadline-block project)) err-invalid-input)
    (asserts! (<= new-total (get max-funding project)) err-insufficient-funds)
    (asserts! (<= new-patron-total max-individual) err-invalid-input)
    (asserts! (>= amount (var-get min-funding-amount)) err-invalid-input)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update contribution
    (map-set contributions
      { project-id: project-id, patron: tx-sender }
      {
        amount: new-patron-total,
        ownership-percentage: (/ (* new-patron-total u10000) (get max-funding project)),
        contributed-at: stacks-block-height,
        can-withdraw: true
      }
    )
    
    ;; Update project funding
    (map-set projects
      { project-id: project-id }
      (merge project { 
        current-funding: new-total,
        is-funded: (>= new-total (get funding-goal project))
      })
    )
    
    ;; Update patron stats
    (update-patron-stats tx-sender amount)
    
    (ok true)
  )
)

;; Complete a milestone (artist only)
(define-public (complete-milestone (project-id uint) (milestone-id uint) (description (string-ascii 128)) (funding-release uint))
  (let (
    (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    (existing-milestone (map-get? milestones { project-id: project-id, milestone-id: milestone-id }))
  )
    (asserts! (not (var-get emergency-pause)) err-unauthorized)
    (asserts! (is-eq tx-sender (get artist project)) err-unauthorized)
    (asserts! (get is-funded project) err-project-not-funded)
    (asserts! (is-none existing-milestone) err-already-exists)
    (asserts! (<= milestone-id (get milestones-total project)) err-invalid-input)
    
    ;; Create milestone with voting period
    (map-set milestones
      { project-id: project-id, milestone-id: milestone-id }
      {
        description: description,
        funding-release: funding-release,
        is-completed: false,
        completion-votes: u0,
        total-voting-power: (get current-funding project),
        voting-deadline: (+ stacks-block-height (var-get voting-period)),
        completed-at: u0
      }
    )
    
    (ok true)
  )
)

;; Vote on milestone completion
(define-public (vote-on-milestone (project-id uint) (milestone-id uint) (approve bool))
  (let (
    (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    (milestone (unwrap! (map-get? milestones { project-id: project-id, milestone-id: milestone-id }) err-not-found))
    (contribution (unwrap! (map-get? contributions { project-id: project-id, patron: tx-sender }) err-unauthorized))
    (existing-vote (map-get? milestone-votes { project-id: project-id, milestone-id: milestone-id, voter: tx-sender }))
    (voting-power (get amount contribution))
  )
    (asserts! (not (var-get emergency-pause)) err-unauthorized)
    (asserts! (is-none existing-vote) err-already-voted)
    (asserts! (<= stacks-block-height (get voting-deadline milestone)) err-voting-period-ended)
    (asserts! (not (get is-completed milestone)) err-milestone-not-ready)
    
    ;; Record vote
    (map-set milestone-votes
      { project-id: project-id, milestone-id: milestone-id, voter: tx-sender }
      {
        vote: approve,
        voting-power: voting-power,
        voted-at: stacks-block-height
      }
    )
    
    ;; Update milestone vote count if approved
    (if approve
      (map-set milestones
        { project-id: project-id, milestone-id: milestone-id }
        (merge milestone { completion-votes: (+ (get completion-votes milestone) voting-power) })
      )
      true
    )
    
    ;; Check if milestone should be completed (>50% approval)
    (let (
      (updated-milestone (unwrap! (map-get? milestones { project-id: project-id, milestone-id: milestone-id }) err-not-found))
      (approval-rate (/ (* (get completion-votes updated-milestone) u10000) (get total-voting-power updated-milestone)))
    )
      (if (>= approval-rate u5000) ;; 50% threshold
        (begin
          ;; Mark milestone as completed
          (map-set milestones
            { project-id: project-id, milestone-id: milestone-id }
            (merge updated-milestone { is-completed: true, completed-at: stacks-block-height })
          )
          
          ;; Release funds to artist
          (try! (as-contract (stx-transfer? (get funding-release updated-milestone) tx-sender (get artist project))))
          
          ;; Update project milestone count
          (map-set projects
            { project-id: project-id }
            (merge project { milestones-completed: (+ (get milestones-completed project) u1) })
          )
          
          (ok true)
        )
        (ok true)
      )
    )
  )
)

;; Withdraw contribution (before funding goal is met)
(define-public (withdraw-contribution (project-id uint))
  (let (
    (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    (contribution (unwrap! (map-get? contributions { project-id: project-id, patron: tx-sender }) err-not-found))
    (withdraw-amount (get amount contribution))
  )
    (asserts! (not (var-get emergency-pause)) err-unauthorized)
    (asserts! (get can-withdraw contribution) err-unauthorized)
    (asserts! (not (get is-funded project)) err-project-completed)
    (asserts! (> withdraw-amount u0) err-insufficient-funds)
    
    ;; Transfer funds back to patron
    (try! (as-contract (stx-transfer? withdraw-amount tx-sender tx-sender)))
    
    ;; Update project funding
    (map-set projects
      { project-id: project-id }
      (merge project { current-funding: (- (get current-funding project) withdraw-amount) })
    )
    
    ;; Remove contribution record
    (map-delete contributions { project-id: project-id, patron: tx-sender })
    
    (ok true)
  )
)

;; Emergency pause (owner only)
(define-public (emergency-pause-toggle)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-pause (not (var-get emergency-pause)))
    (ok (var-get emergency-pause))
  )
)

;; Read-only Functions

(define-read-only (get-project-details (project-id uint))
  (map-get? projects { project-id: project-id })
)

(define-read-only (get-patron-info (project-id uint) (patron principal))
  (map-get? contributions { project-id: project-id, patron: patron })
)

(define-read-only (get-milestone-status (project-id uint) (milestone-id uint))
  (map-get? milestones { project-id: project-id, milestone-id: milestone-id })
)

(define-read-only (get-funding-progress (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project (some {
      current: (get current-funding project),
      goal: (get funding-goal project),
      max: (get max-funding project),
      progress-rate: (/ (* (get current-funding project) u10000) (get funding-goal project))
    })
    none
  )
)

(define-read-only (get-patron-stats (patron principal))
  (default-to { total-contributed: u0, projects-supported: u0, reputation-score: u0, last-activity: u0 }
    (map-get? patron-stats { patron: patron }))
)

(define-read-only (get-artist-stats (artist principal))
  (default-to { projects-created: u0, total-funded: u0, success-rate: u0, reputation-score: u0 }
    (map-get? artist-stats { artist: artist }))
)

(define-read-only (get-contract-info)
  {
    total-projects: (- (var-get next-project-id) u1),
    platform-fee: (var-get platform-fee-rate),
    min-funding: (var-get min-funding-amount),
    is-paused: (var-get emergency-pause),
    voting-period: (var-get voting-period)
  }
)

;; Private Functions

(define-private (update-patron-stats (patron principal) (amount uint))
  (let (
    (current-stats (get-patron-stats patron))
  )
    (map-set patron-stats
      { patron: patron }
      {
        total-contributed: (+ (get total-contributed current-stats) amount),
        projects-supported: (+ (get projects-supported current-stats) u1),
        reputation-score: (calculate-patron-reputation patron),
        last-activity: stacks-block-height
      }
    )
  )
)

(define-private (update-artist-stats (artist principal) (projects-increment uint) (funding-increment uint))
  (let (
    (current-stats (get-artist-stats artist))
  )
    (map-set artist-stats
      { artist: artist }
      {
        projects-created: (+ (get projects-created current-stats) projects-increment),
        total-funded: (+ (get total-funded current-stats) funding-increment),
        success-rate: (calculate-artist-success-rate artist),
        reputation-score: (calculate-artist-reputation artist)
      }
    )
  )
)

(define-private (calculate-patron-reputation (patron principal))
  (let (
    (stats (get-patron-stats patron))
    (base-score (/ (get total-contributed stats) u1000000)) ;; 1 point per STX
    (project-bonus (* (get projects-supported stats) u10)) ;; 10 points per project
  )
    (+ base-score project-bonus)
  )
)

(define-private (calculate-artist-reputation (artist principal))
  (let (
    (stats (get-artist-stats artist))
    (success-bonus (* (get success-rate stats) u100))
    (volume-bonus (/ (get total-funded stats) u10000000)) ;; 1 point per 10 STX
  )
    (+ success-bonus volume-bonus)
  )
)

(define-private (calculate-artist-success-rate (artist principal))
  (let (
    (stats (get-artist-stats artist))
  )
    (if (> (get projects-created stats) u0)
      ;; This would need more complex logic to track successful vs failed projects
      u7500 ;; Default 75% success rate
      u0
    )
  )
)

;; title: art-fund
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

