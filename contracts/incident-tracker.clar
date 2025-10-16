;; Incident Tracker - Neighborhood Watch Incident Reporting System
;; Handles incident reporting, verification, rewards, and safety metrics

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MIN_VERIFICATION_SCORE u50) ;; Minimum reputation to verify
(define-constant REPORT_COOLDOWN u6) ;; 6 blocks between reports (~1 hour)
(define-constant VERIFICATION_PERIOD u144) ;; 24 hours to verify incidents
(define-constant VERIFICATION_THRESHOLD u3) ;; Minimum verifiers needed

;; Reward amounts
(define-constant BASIC_REPORT_REWARD u10)
(define-constant VERIFIED_REPORT_REWARD u25)
(define-constant HIGH_PRIORITY_BONUS u15)
(define-constant VERIFICATION_REWARD u5)

;; Severity levels
(define-constant SEVERITY_LOW u1)
(define-constant SEVERITY_MEDIUM u2)
(define-constant SEVERITY_HIGH u3)
(define-constant SEVERITY_CRITICAL u4)

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u2001))
(define-constant ERR_NOT_MEMBER (err u2002))
(define-constant ERR_COOLDOWN_ACTIVE (err u2003))
(define-constant ERR_INCIDENT_NOT_FOUND (err u2004))
(define-constant ERR_ALREADY_VERIFIED (err u2005))
(define-constant ERR_VERIFICATION_ENDED (err u2006))
(define-constant ERR_INVALID_SEVERITY (err u2007))
(define-constant ERR_INSUFFICIENT_REPUTATION (err u2008))
(define-constant ERR_SELF_VERIFICATION (err u2009))
(define-constant ERR_ALREADY_REWARDED (err u2010))

;; ===== DATA STRUCTURES =====

;; Incident reports
(define-map incidents
    uint
    {
        reporter: principal,
        description: (string-ascii 300),
        location: (string-ascii 100),
        severity: uint,
        reported-at: uint,
        verification-deadline: uint,
        verified: bool,
        verification-count: uint,
        false-report: bool,
        reward-distributed: bool,
        safety-impact: uint
    }
)

;; Track incident verifications
(define-map incident-verifications
    {incident-id: uint, verifier: principal}
    {verified: bool, timestamp: uint, comment: (string-ascii 200)}
)

;; Reporter stats and cooldowns
(define-map reporter-stats
    principal
    {
        total-reports: uint,
        verified-reports: uint,
        false-reports: uint,
        last-report-block: uint,
        reputation-score: uint,
        total-rewards: uint
    }
)

;; Area safety metrics
(define-map area-metrics
    (string-ascii 100) ;; area identifier
    {
        total-incidents: uint,
        high-severity-incidents: uint,
        last-incident-block: uint,
        safety-score: uint, ;; 0-100 scale
        trend: int ;; positive = improving, negative = declining
    }
)

;; ===== STORAGE VARIABLES =====
(define-data-var next-incident-id uint u1)
(define-data-var total-incidents uint u0)
(define-data-var total-verified uint u0)
(define-data-var total-rewards-distributed uint u0)
(define-data-var system-active bool true)

;; ===== PRIVATE FUNCTIONS =====

(define-private (is-valid-severity (severity uint))
    (and (>= severity SEVERITY_LOW) (<= severity SEVERITY_CRITICAL))
)

(define-private (calculate-safety-impact (severity uint) (area (string-ascii 100)))
    (let (
        (base-impact (if (is-eq severity SEVERITY_CRITICAL) u40
                     (if (is-eq severity SEVERITY_HIGH) u20
                     (if (is-eq severity SEVERITY_MEDIUM) u10 u5))))
        (area-data (default-to 
            {total-incidents: u0, high-severity-incidents: u0, last-incident-block: u0, safety-score: u100, trend: 0}
            (map-get? area-metrics area)
        ))
        (recent-incidents (if (< (- stacks-block-height (get last-incident-block area-data)) u1008) ;; ~1 week
            (get total-incidents area-data) u0))
    )
        (+ base-impact (/ recent-incidents u5)) ;; Increase impact if many recent incidents
    )
)

(define-private (update-area-safety (area (string-ascii 100)) (severity uint))
    (let (
        (current-metrics (default-to 
            {total-incidents: u0, high-severity-incidents: u0, last-incident-block: u0, safety-score: u100, trend: 0}
            (map-get? area-metrics area)
        ))
        (new-total (+ (get total-incidents current-metrics) u1))
        (new-high-severity (if (>= severity SEVERITY_HIGH) 
            (+ (get high-severity-incidents current-metrics) u1)
            (get high-severity-incidents current-metrics)))
        (safety-impact (calculate-safety-impact severity area))
        (new-safety-score (if (> (get safety-score current-metrics) safety-impact)
            (- (get safety-score current-metrics) safety-impact)
            u0))
    )
        (map-set area-metrics area {
            total-incidents: new-total,
            high-severity-incidents: new-high-severity,
            last-incident-block: stacks-block-height,
            safety-score: new-safety-score,
            trend: (if (< new-safety-score (get safety-score current-metrics)) -1 0)
        })
        new-safety-score
    )
)

(define-private (can-verify (verifier principal) (reporter principal))
    (let (
        (verifier-stats (default-to 
            {total-reports: u0, verified-reports: u0, false-reports: u0, 
             last-report-block: u0, reputation-score: u10, total-rewards: u0}
            (map-get? reporter-stats verifier)
        ))
    )
        (and
            (not (is-eq verifier reporter)) ;; Can't verify own reports
            (>= (get reputation-score verifier-stats) MIN_VERIFICATION_SCORE)
        )
    )
)

;; ===== PUBLIC FUNCTIONS =====

;; Report a new incident
(define-public (report-incident (description (string-ascii 300)) (severity uint) (location (string-ascii 100)))
    (let (
        (sender tx-sender)
        (incident-id (var-get next-incident-id))
        (reporter-data (default-to 
            {total-reports: u0, verified-reports: u0, false-reports: u0,
             last-report-block: u0, reputation-score: u10, total-rewards: u0}
            (map-get? reporter-stats sender)
        ))
    )
        (asserts! (var-get system-active) ERR_NOT_AUTHORIZED)
        (asserts! (is-valid-severity severity) ERR_INVALID_SEVERITY)
        (asserts! (> stacks-block-height (+ (get last-report-block reporter-data) REPORT_COOLDOWN)) ERR_COOLDOWN_ACTIVE)
        
        ;; Create incident record
        (map-set incidents incident-id {
            reporter: sender,
            description: description,
            location: location,
            severity: severity,
            reported-at: stacks-block-height,
            verification-deadline: (+ stacks-block-height VERIFICATION_PERIOD),
            verified: false,
            verification-count: u0,
            false-report: false,
            reward-distributed: false,
            safety-impact: (calculate-safety-impact severity location)
        })
        
        ;; Update reporter stats
        (map-set reporter-stats sender
            (merge reporter-data {
                total-reports: (+ (get total-reports reporter-data) u1),
                last-report-block: stacks-block-height
            })
        )
        
        ;; Update area safety metrics
        (update-area-safety location severity)
        
        ;; Update counters
        (var-set next-incident-id (+ incident-id u1))
        (var-set total-incidents (+ (var-get total-incidents) u1))
        
        ;; Distribute basic report reward - handled by calling contract
        ;; (try! (contract-call? .watch-dao distribute-rewards sender BASIC_REPORT_REWARD))
        
        (ok incident-id)
    )
)

;; Verify an incident report
(define-public (verify-incident (incident-id uint) (is-valid bool) (comment (string-ascii 200)))
    (let (
        (sender tx-sender)
        (incident-data (unwrap! (map-get? incidents incident-id) ERR_INCIDENT_NOT_FOUND))
        (verification-key {incident-id: incident-id, verifier: sender})
    )
        (asserts! (var-get system-active) ERR_NOT_AUTHORIZED)
        (asserts! (<= stacks-block-height (get verification-deadline incident-data)) ERR_VERIFICATION_ENDED)
        (asserts! (can-verify sender (get reporter incident-data)) ERR_INSUFFICIENT_REPUTATION)
        (asserts! (is-none (map-get? incident-verifications verification-key)) ERR_ALREADY_VERIFIED)
        
        ;; Record verification
        (map-set incident-verifications verification-key {
            verified: is-valid,
            timestamp: stacks-block-height,
            comment: comment
        })
        
        ;; Update incident verification count
        (let (
            (new-verification-count (+ (get verification-count incident-data) u1))
            (is-now-verified (>= new-verification-count VERIFICATION_THRESHOLD))
        )
            (map-set incidents incident-id
                (merge incident-data {
                    verification-count: new-verification-count,
                    verified: (if is-valid is-now-verified false)
                })
            )
            
            ;; Reward verifier - handled by calling contract
            ;; (try! (contract-call? .watch-dao distribute-rewards sender VERIFICATION_REWARD))
            
            (ok {verified: is-valid, total-verifications: new-verification-count})
        )
    )
)

;; Distribute rewards for verified incidents
(define-public (distribute-incident-rewards (incident-id uint))
    (let (
        (incident-data (unwrap! (map-get? incidents incident-id) ERR_INCIDENT_NOT_FOUND))
        (reporter (get reporter incident-data))
        (severity (get severity incident-data))
    )
        (asserts! (var-get system-active) ERR_NOT_AUTHORIZED)
        (asserts! (get verified incident-data) ERR_NOT_AUTHORIZED)
        (asserts! (not (get reward-distributed incident-data)) ERR_ALREADY_REWARDED)
        (asserts! (> stacks-block-height (get verification-deadline incident-data)) ERR_VERIFICATION_ENDED)
        
        ;; Calculate total reward
        (let (
            (base-reward VERIFIED_REPORT_REWARD)
            (priority-bonus (if (>= severity SEVERITY_HIGH) HIGH_PRIORITY_BONUS u0))
            (total-reward (+ base-reward priority-bonus))
        )
            ;; Mark as rewarded
            (map-set incidents incident-id
                (merge incident-data {reward-distributed: true})
            )
            
            ;; Update reporter stats
            (let (
                (reporter-data (default-to 
                    {total-reports: u0, verified-reports: u0, false-reports: u0,
                     last-report-block: u0, reputation-score: u10, total-rewards: u0}
                    (map-get? reporter-stats reporter)
                ))
            )
                (map-set reporter-stats reporter
                    (merge reporter-data {
                        verified-reports: (+ (get verified-reports reporter-data) u1),
                        reputation-score: (+ (get reputation-score reporter-data) u5),
                        total-rewards: (+ (get total-rewards reporter-data) total-reward)
                    })
                )
            )
            
            ;; Distribute rewards - handled by calling contract
            ;; (try! (contract-call? .watch-dao distribute-rewards reporter total-reward))
            
            ;; Update global stats
            (var-set total-verified (+ (var-get total-verified) u1))
            (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) total-reward))
            
            (ok total-reward)
        )
    )
)

;; Mark incident as false report
(define-public (mark-false-report (incident-id uint))
    (let (
        (incident-data (unwrap! (map-get? incidents incident-id) ERR_INCIDENT_NOT_FOUND))
        (reporter (get reporter incident-data))
    )
        (asserts! (or (is-eq tx-sender CONTRACT_OWNER) (is-eq tx-sender (as-contract tx-sender))) ERR_NOT_AUTHORIZED)
        (asserts! (> stacks-block-height (get verification-deadline incident-data)) ERR_VERIFICATION_ENDED)
        
        ;; Mark as false report
        (map-set incidents incident-id
            (merge incident-data {false-report: true})
        )
        
        ;; Penalize reporter
        (let (
            (reporter-data (default-to 
                {total-reports: u0, verified-reports: u0, false-reports: u0,
                 last-report-block: u0, reputation-score: u10, total-rewards: u0}
                (map-get? reporter-stats reporter)
            ))
        )
            (map-set reporter-stats reporter
                (merge reporter-data {
                    false-reports: (+ (get false-reports reporter-data) u1),
                    reputation-score: (if (>= (get reputation-score reporter-data) u10)
                        (- (get reputation-score reporter-data) u10) u0)
                })
            )
        )
        
        (ok incident-id)
    )
)

;; ===== READ-ONLY FUNCTIONS =====

(define-read-only (get-incident (incident-id uint))
    (map-get? incidents incident-id)
)

(define-read-only (get-incident-verification (incident-id uint) (verifier principal))
    (map-get? incident-verifications {incident-id: incident-id, verifier: verifier})
)

(define-read-only (get-reporter-stats (reporter principal))
    (map-get? reporter-stats reporter)
)

(define-read-only (get-area-metrics (area (string-ascii 100)))
    (map-get? area-metrics area)
)

(define-read-only (get-system-stats)
    {
        total-incidents: (var-get total-incidents),
        total-verified: (var-get total-verified),
        total-rewards-distributed: (var-get total-rewards-distributed),
        next-incident-id: (var-get next-incident-id),
        system-active: (var-get system-active)
    }
)

(define-read-only (can-reporter-submit (reporter principal))
    (let (
        (reporter-data (default-to 
            {total-reports: u0, verified-reports: u0, false-reports: u0,
             last-report-block: u0, reputation-score: u10, total-rewards: u0}
            (map-get? reporter-stats reporter)
        ))
    )
        (> stacks-block-height (+ (get last-report-block reporter-data) REPORT_COOLDOWN))
    )
)

(define-read-only (is-incident-verified (incident-id uint))
    (match (map-get? incidents incident-id)
        incident-data (get verified incident-data)
        false
    )
)

(define-read-only (calculate-area-safety-score (area (string-ascii 100)))
    (match (map-get? area-metrics area)
        metrics (get safety-score metrics)
        u100 ;; Default score for areas with no incidents
    )
)

;; title: incident-tracker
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

