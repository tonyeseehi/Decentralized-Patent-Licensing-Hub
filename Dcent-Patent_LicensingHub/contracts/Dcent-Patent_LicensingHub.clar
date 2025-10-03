;; Decentralized Patent Licensing Hub
;; A smart contract for registering patents, managing licenses, and handling royalty payments

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-price (err u104))
(define-constant err-insufficient-payment (err u105))
(define-constant err-license-expired (err u106))
(define-constant err-patent-inactive (err u107))
(define-constant err-invalid-duration (err u108))
(define-constant err-transfer-failed (err u109))

;; Data Variables
(define-data-var patent-counter uint u0)
(define-data-var license-counter uint u0)
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (basis points)

;; Patent Status
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-INACTIVE u2)
(define-constant STATUS-EXPIRED u3)

;; License Types
(define-constant LICENSE-EXCLUSIVE u1)
(define-constant LICENSE-NON-EXCLUSIVE u2)
(define-constant LICENSE-SUBLICENSABLE u3)

;; Data Maps

;; Patent Registry
(define-map patents
    { patent-id: uint }
    {
        owner: principal,
        title: (string-ascii 100),
        description: (string-ascii 500),
        ipfs-hash: (string-ascii 64),
        registration-time: uint,
        status: uint,
        license-price: uint,
        exclusive-license-price: uint,
        total-licenses: uint,
        total-revenue: uint
    }
)

;; License Registry
(define-map licenses
    { license-id: uint }
    {
        patent-id: uint,
        licensee: principal,
        license-type: uint,
        purchase-time: uint,
        duration: uint, ;; in seconds
        expiry-time: uint,
        price-paid: uint,
        active: bool
    }
)

;; Track patents owned by each user
(define-map user-patents
    { owner: principal, patent-id: uint }
    { exists: bool }
)

;; Track licenses held by each user
(define-map user-licenses
    { licensee: principal, license-id: uint }
    { exists: bool }
)

;; Track active licenses for patent-licensee pairs
(define-map active-patent-licenses
    { licensee: principal, patent-id: uint }
    { 
        license-id: uint,
        expiry-time: uint,
        active: bool
    }
)

;; Royalty tracking
(define-map royalty-balances
    { owner: principal }
    { balance: uint }
)

;; Patent metadata for extended info
(define-map patent-metadata
    { patent-id: uint }
    {
        category: (string-ascii 50),
        jurisdiction: (string-ascii 50),
        expiration-date: uint,
        tags: (string-ascii 200)
    }
)

;; Read-only functions

(define-read-only (get-patent (patent-id uint))
    (map-get? patents { patent-id: patent-id })
)

(define-read-only (get-license (license-id uint))
    (map-get? licenses { license-id: license-id })
)

(define-read-only (get-patent-metadata (patent-id uint))
    (map-get? patent-metadata { patent-id: patent-id })
)

(define-read-only (get-royalty-balance (owner principal))
    (default-to 
        { balance: u0 }
        (map-get? royalty-balances { owner: owner })
    )
)

(define-read-only (get-platform-fee)
    (var-get platform-fee-percentage)
)

(define-read-only (get-patent-count)
    (var-get patent-counter)
)

(define-read-only (get-license-count)
    (var-get license-counter)
)

(define-read-only (is-license-valid (license-id uint))
    (match (map-get? licenses { license-id: license-id })
        license-data
        (let
            (
                (current-time (unwrap-panic (get-stacks-block-info? time u0)))
            )
            (and 
                (get active license-data)
                (< current-time (get expiry-time license-data))
            )
        )
        false
    )
)

(define-read-only (has-valid-license (licensee principal) (patent-id uint))
    (match (map-get? active-patent-licenses { licensee: licensee, patent-id: patent-id })
        license-record
        (let
            (
                (current-time (unwrap-panic (get-stacks-block-info? time u0)))
            )
            (and 
                (get active license-record)
                (< current-time (get expiry-time license-record))
            )
        )
        false
    )
)

;; Public functions

;; Register a new patent
(define-public (register-patent 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (ipfs-hash (string-ascii 64))
    (license-price uint)
    (exclusive-price uint)
    (category (string-ascii 50))
    (jurisdiction (string-ascii 50))
    (expiration-date uint))
    (let
        (
            (patent-id (+ (var-get patent-counter) u1))
            (current-time (unwrap-panic (get-stacks-block-info? time u0)))
        )
        (asserts! (> license-price u0) err-invalid-price)
        (asserts! (> exclusive-price license-price) err-invalid-price)
        
        ;; Create patent record
        (map-set patents
            { patent-id: patent-id }
            {
                owner: tx-sender,
                title: title,
                description: description,
                ipfs-hash: ipfs-hash,
                registration-time: current-time,
                status: STATUS-ACTIVE,
                license-price: license-price,
                exclusive-license-price: exclusive-price,
                total-licenses: u0,
                total-revenue: u0
            }
        )
        
        ;; Set metadata
        (map-set patent-metadata
            { patent-id: patent-id }
            {
                category: category,
                jurisdiction: jurisdiction,
                expiration-date: expiration-date,
                tags: ""
            }
        )
        
        ;; Track ownership
        (map-set user-patents
            { owner: tx-sender, patent-id: patent-id }
            { exists: true }
        )
        
        ;; Increment counter
        (var-set patent-counter patent-id)
        
        (ok patent-id)
    )
)

;; Purchase a license
(define-public (purchase-license 
    (patent-id uint)
    (license-type uint)
    (duration uint)) ;; duration in seconds
    (let
        (
            (patent (unwrap! (map-get? patents { patent-id: patent-id }) err-not-found))
            (license-id (+ (var-get license-counter) u1))
            (current-time (unwrap-panic (get-stacks-block-info? time u0)))
            (price (if (is-eq license-type LICENSE-EXCLUSIVE)
                      (get exclusive-license-price patent)
                      (get license-price patent)))
            (platform-fee (/ (* price (var-get platform-fee-percentage)) u10000))
            (owner-payment (- price platform-fee))
            (expiry-time (+ current-time duration))
        )
        ;; Validations
        (asserts! (is-eq (get status patent) STATUS-ACTIVE) err-patent-inactive)
        (asserts! (> duration u0) err-invalid-duration)
        (asserts! (or 
            (is-eq license-type LICENSE-EXCLUSIVE)
            (is-eq license-type LICENSE-NON-EXCLUSIVE)
            (is-eq license-type LICENSE-SUBLICENSABLE)) err-unauthorized)
        
        ;; Transfer payment to patent owner
        (unwrap! (stx-transfer? owner-payment tx-sender (get owner patent)) err-transfer-failed)
        
        ;; Transfer platform fee to contract owner
        (unwrap! (stx-transfer? platform-fee tx-sender contract-owner) err-transfer-failed)
        
        ;; Create license
        (map-set licenses
            { license-id: license-id }
            {
                patent-id: patent-id,
                licensee: tx-sender,
                license-type: license-type,
                purchase-time: current-time,
                duration: duration,
                expiry-time: expiry-time,
                price-paid: price,
                active: true
            }
        )
        
        ;; Track user license
        (map-set user-licenses
            { licensee: tx-sender, license-id: license-id }
            { exists: true }
        )
        
        ;; Track active license for this patent-licensee pair
        (map-set active-patent-licenses
            { licensee: tx-sender, patent-id: patent-id }
            {
                license-id: license-id,
                expiry-time: expiry-time,
                active: true
            }
        )
        
        ;; Update patent stats
        (map-set patents
            { patent-id: patent-id }
            (merge patent {
                total-licenses: (+ (get total-licenses patent) u1),
                total-revenue: (+ (get total-revenue patent) price)
            })
        )
        
        ;; Update royalty balance
        (map-set royalty-balances
            { owner: (get owner patent) }
            { balance: (+ (get balance (get-royalty-balance (get owner patent))) owner-payment) }
        )
        
        ;; Increment counter
        (var-set license-counter license-id)
        
        (ok license-id)
    )
)

;; Revoke a license (patent owner only)
(define-public (revoke-license (license-id uint))
    (let
        (
            (license (unwrap! (map-get? licenses { license-id: license-id }) err-not-found))
            (patent (unwrap! (map-get? patents { patent-id: (get patent-id license) }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
        
        (map-set licenses
            { license-id: license-id }
            (merge license { active: false })
        )
        
        ;; Update active patent license tracking
        (map-set active-patent-licenses
            { licensee: (get licensee license), patent-id: (get patent-id license) }
            {
                license-id: license-id,
                expiry-time: (get expiry-time license),
                active: false
            }
        )
        
        (ok true)
    )
)

;; Update patent status
(define-public (update-patent-status (patent-id uint) (new-status uint))
    (let
        (
            (patent (unwrap! (map-get? patents { patent-id: patent-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
        
        (map-set patents
            { patent-id: patent-id }
            (merge patent { status: new-status })
        )
        
        (ok true)
    )
)

;; Update license prices
(define-public (update-license-prices 
    (patent-id uint)
    (new-license-price uint)
    (new-exclusive-price uint))
    (let
        (
            (patent (unwrap! (map-get? patents { patent-id: patent-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
        (asserts! (> new-license-price u0) err-invalid-price)
        (asserts! (> new-exclusive-price new-license-price) err-invalid-price)
        
        (map-set patents
            { patent-id: patent-id }
            (merge patent {
                license-price: new-license-price,
                exclusive-license-price: new-exclusive-price
            })
        )
        
        (ok true)
    )
)

;; Transfer patent ownership
(define-public (transfer-patent (patent-id uint) (new-owner principal))
    (let
        (
            (patent (unwrap! (map-get? patents { patent-id: patent-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get owner patent)) err-unauthorized)
        
        ;; Remove old ownership tracking
        (map-delete user-patents { owner: tx-sender, patent-id: patent-id })
        
        ;; Add new ownership tracking
        (map-set user-patents
            { owner: new-owner, patent-id: patent-id }
            { exists: true }
        )
        
        ;; Update patent owner
        (map-set patents
            { patent-id: patent-id }
            (merge patent { owner: new-owner })
        )
        
        (ok true)
    )
)

;; Admin function to update platform fee
(define-public (set-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-price) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)