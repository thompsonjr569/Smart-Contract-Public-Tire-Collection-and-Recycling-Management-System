;; Illegal Tire Dumping Prevention Contract
;; Monitors and prevents unauthorized tire disposal in public areas

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-INVALID-INPUT (err u301))
(define-constant ERR-NOT-FOUND (err u302))
(define-constant ERR-ALREADY-REPORTED (err u303))
(define-constant ERR-INVALID-STATUS (err u304))

;; Data Variables
(define-data-var next-report-id uint u1)
(define-data-var next-inspector-id uint u1)
(define-data-var base-penalty-amount uint u1000)

;; Data Maps
(define-map dumping-reports uint {
  reporter: principal,
  location: (string-ascii 200),
  tire-count: uint,
  report-date: uint,
  description: (string-ascii 500),
  status: (string-ascii 20),
  inspector: (optional principal),
  investigation-date: (optional uint),
  penalty-issued: bool,
  penalty-amount: uint
})

(define-map authorized-inspectors principal {
  inspector-id: uint,
  name: (string-ascii 100),
  jurisdiction: (string-ascii 100),
  authorization-date: uint,
  is-active: bool
})

(define-map location-violations (string-ascii 200) {
  total-reports: uint,
  confirmed-violations: uint,
  total-penalties: uint,
  last-incident-date: uint
})

(define-map reporter-rewards principal uint)

;; Public Functions

;; Authorize inspector
(define-public (authorize-inspector (inspector principal) (name (string-ascii 100)) (jurisdiction (string-ascii 100)))
  (let ((inspector-id (var-get next-inspector-id)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> (len name) u0) ERR-INVALID-INPUT)

    (map-set authorized-inspectors inspector {
      inspector-id: inspector-id,
      name: name,
      jurisdiction: jurisdiction,
      authorization-date: block-height,
      is-active: true
    })

    (var-set next-inspector-id (+ inspector-id u1))
    (ok inspector-id)))

;; Report illegal dumping
(define-public (report-illegal-dumping
  (location (string-ascii 200))
  (tire-count uint)
  (description (string-ascii 500)))

  (let ((report-id (var-get next-report-id))
        (location-data (default-to {total-reports: u0, confirmed-violations: u0, total-penalties: u0, last-incident-date: u0}
                       (map-get? location-violations location))))

    (asserts! (> (len location) u0) ERR-INVALID-INPUT)
    (asserts! (> tire-count u0) ERR-INVALID-INPUT)
    (asserts! (> (len description) u0) ERR-INVALID-INPUT)

    (map-set dumping-reports report-id {
      reporter: tx-sender,
      location: location,
      tire-count: tire-count,
      report-date: block-height,
      description: description,
      status: "reported",
      inspector: none,
      investigation-date: none,
      penalty-issued: false,
      penalty-amount: u0
    })

    ;; Update location statistics
    (map-set location-violations location
      (merge location-data {
        total-reports: (+ (get total-reports location-data) u1),
        last-incident-date: block-height
      }))

    (var-set next-report-id (+ report-id u1))
    (ok report-id)))

;; Investigate report (for authorized inspectors)
(define-public (investigate-report (report-id uint) (confirmed bool))
  (let ((report (unwrap! (map-get? dumping-reports report-id) ERR-NOT-FOUND))
        (inspector-auth (unwrap! (map-get? authorized-inspectors tx-sender) ERR-NOT-AUTHORIZED)))

    (asserts! (get is-active inspector-auth) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status report) "reported") ERR-INVALID-STATUS)

    (let ((new-status (if confirmed "confirmed" "dismissed"))
          (penalty-amount (if confirmed
                            (* (var-get base-penalty-amount) (get tire-count report))
                            u0)))

      (map-set dumping-reports report-id
        (merge report {
          status: new-status,
          inspector: (some tx-sender),
          investigation-date: (some block-height),
          penalty-issued: confirmed,
          penalty-amount: penalty-amount
        }))

      ;; Update location statistics if confirmed
      (if confirmed
        (let ((location-data (unwrap-panic (map-get? location-violations (get location report)))))
          (map-set location-violations (get location report)
            (merge location-data {
              confirmed-violations: (+ (get confirmed-violations location-data) u1),
              total-penalties: (+ (get total-penalties location-data) penalty-amount)
            }))

          ;; Reward reporter for confirmed report
          (map-set reporter-rewards (get reporter report)
            (+ (default-to u0 (map-get? reporter-rewards (get reporter report))) (/ penalty-amount u10))))
        true)

      (ok confirmed))))

;; Update penalty base amount (admin only)
(define-public (update-base-penalty (new-amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> new-amount u0) ERR-INVALID-INPUT)
    (var-set base-penalty-amount new-amount)
    (ok true)))

;; Deactivate inspector
(define-public (deactivate-inspector (inspector principal))
  (let ((inspector-auth (unwrap! (map-get? authorized-inspectors inspector) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)

    (map-set authorized-inspectors inspector
      (merge inspector-auth {is-active: false}))

    (ok true)))

;; Read-only Functions

(define-read-only (get-dumping-report (report-id uint))
  (map-get? dumping-reports report-id))

(define-read-only (get-inspector-info (inspector principal))
  (map-get? authorized-inspectors inspector))

(define-read-only (get-location-violations (location (string-ascii 200)))
  (map-get? location-violations location))

(define-read-only (get-reporter-rewards (reporter principal))
  (default-to u0 (map-get? reporter-rewards reporter)))

(define-read-only (is-authorized-inspector (inspector principal))
  (match (map-get? authorized-inspectors inspector)
    auth (get is-active auth)
    false))

(define-read-only (get-base-penalty-amount)
  (var-get base-penalty-amount))

(define-read-only (calculate-location-risk-score (location (string-ascii 200)))
  (match (map-get? location-violations location)
    data
      (let ((total-reports (get total-reports data))
            (confirmed-rate (if (> total-reports u0)
                             (/ (* (get confirmed-violations data) u100) total-reports)
                             u0))
            (recency-factor (if (> (get last-incident-date data) (- block-height u1000)) u2 u1)))
        (ok (* confirmed-rate recency-factor)))
    (ok u0)))
