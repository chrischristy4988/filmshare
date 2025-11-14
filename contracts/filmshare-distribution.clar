;; FilmShare Distribution Rights Contract
;; Enables tokenized film distribution with transparent revenue sharing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-insufficient-funds (err u106))
(define-constant err-no-tokens (err u107))
(define-constant err-sale-ended (err u108))
(define-constant err-sale-not-started (err u109))
(define-constant err-invalid-parameters (err u110))
(define-constant err-transfer-failed (err u111))
(define-constant err-nothing-to-claim (err u112))
(define-constant err-film-inactive (err u113))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% represented as 250 basis points
(define-data-var total-films-registered uint u0)
(define-data-var platform-revenue uint u0)

;; Data Maps

;; Film registry storing all film information
(define-map films
    { film-id: uint }
    {
        creator: principal,
        title: (string-ascii 100),
        total-supply: uint,
        available-supply: uint,
        token-price: uint,
        total-revenue-deposited: uint,
        total-revenue-distributed: uint,
        revenue-per-token: uint,
        is-active: bool,
        created-at: uint
    }
)

;; Token balances for each holder per film
(define-map token-balances
    { film-id: uint, holder: principal }
    { balance: uint }
)

;; Track claimed revenue per holder per film
(define-map claimed-revenue
    { film-id: uint, holder: principal }
    { amount: uint, last-claim-at: uint }
)

;; Revenue snapshots to track when revenue was added
(define-map revenue-snapshots
    { film-id: uint, snapshot-id: uint }
    { revenue-amount: uint, timestamp: uint, revenue-per-token-at-snapshot: uint }
)

;; Track snapshot count per film
(define-map film-snapshot-count
    { film-id: uint }
    { count: uint }
)

;; Track total tokens held by address across all films
(define-map holder-portfolio
    { holder: principal }
    { total-films: uint, total-tokens: uint }
)

;; Film metadata storage
(define-map film-metadata
    { film-id: uint }
    {
        description: (string-ascii 500),
        genre: (string-ascii 50),
        release-year: uint,
        runtime-minutes: uint
    }
)

;; Read-only functions

(define-read-only (get-film-info (film-id uint))
    (map-get? films { film-id: film-id })
)

(define-read-only (get-film-metadata (film-id uint))
    (map-get? film-metadata { film-id: film-id })
)

(define-read-only (get-token-balance (film-id uint) (holder principal))
    (default-to 
        { balance: u0 }
        (map-get? token-balances { film-id: film-id, holder: holder })
    )
)

(define-read-only (get-claimed-revenue (film-id uint) (holder principal))
    (default-to 
        { amount: u0, last-claim-at: u0 }
        (map-get? claimed-revenue { film-id: film-id, holder: holder })
    )
)

(define-read-only (calculate-claimable-revenue (film-id uint) (holder principal))
    (let
        (
            (film (unwrap! (get-film-info film-id) (err err-not-found)))
            (balance (get balance (get-token-balance film-id holder)))
            (revenue-per-token (get revenue-per-token film))
            (claimed (get amount (get-claimed-revenue film-id holder)))
        )
        (if (is-eq balance u0)
            (ok u0)
            (let
                (
                    (total-entitled (* balance revenue-per-token))
                    (claimable (if (> total-entitled claimed)
                                  (- total-entitled claimed)
                                  u0))
                )
                (ok claimable)
            )
        )
    )
)

(define-read-only (get-holder-portfolio (holder principal))
    (default-to 
        { total-films: u0, total-tokens: u0 }
        (map-get? holder-portfolio { holder: holder })
    )
)

(define-read-only (get-total-films)
    (ok (var-get total-films-registered))
)

(define-read-only (get-platform-fee)
    (ok (var-get platform-fee-percentage))
)

(define-read-only (get-platform-revenue)
    (ok (var-get platform-revenue))
)

;; Private functions

(define-private (update-holder-portfolio (holder principal) (token-change int) (is-new-film bool))
    (let
        (
            (current-portfolio (get-holder-portfolio holder))
            (current-tokens (get total-tokens current-portfolio))
            (current-films (get total-films current-portfolio))
            (new-tokens (if (> token-change 0)
                           (+ current-tokens (to-uint token-change))
                           (- current-tokens (to-uint (* token-change -1)))))
            (new-films (if is-new-film (+ current-films u1) current-films))
        )
        (map-set holder-portfolio
            { holder: holder }
            { total-films: new-films, total-tokens: new-tokens }
        )
    )
)

(define-private (calculate-platform-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u10000)
)

;; Public functions

;; Register a new film on the platform
(define-public (register-film 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (genre (string-ascii 50))
    (release-year uint)
    (runtime-minutes uint)
    (total-supply uint)
    (token-price uint))
    (let
        (
            (film-id (+ (var-get total-films-registered) u1))
        )
        (asserts! (> total-supply u0) err-invalid-parameters)
        (asserts! (> token-price u0) err-invalid-parameters)
        (asserts! (> runtime-minutes u0) err-invalid-parameters)
        
        (map-set films
            { film-id: film-id }
            {
                creator: tx-sender,
                title: title,
                total-supply: total-supply,
                available-supply: total-supply,
                token-price: token-price,
                total-revenue-deposited: u0,
                total-revenue-distributed: u0,
                revenue-per-token: u0,
                is-active: true,
                created-at: stacks-block-height
            }
        )
        
        (map-set film-metadata
            { film-id: film-id }
            {
                description: description,
                genre: genre,
                release-year: release-year,
                runtime-minutes: runtime-minutes
            }
        )
        
        (map-set film-snapshot-count
            { film-id: film-id }
            { count: u0 }
        )
        
        (var-set total-films-registered film-id)
        (ok film-id)
    )
)

;; Purchase distribution tokens for a film
(define-public (purchase-tokens (film-id uint) (amount uint))
    (let
        (
            (film (unwrap! (get-film-info film-id) err-not-found))
            (available (get available-supply film))
            (price (get token-price film))
            (total-cost (* amount price))
            (current-balance (get balance (get-token-balance film-id tx-sender)))
        )
        (asserts! (get is-active film) err-film-inactive)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= available amount) err-insufficient-balance)
        
        (try! (stx-transfer? total-cost tx-sender (get creator film)))
        
        (map-set films
            { film-id: film-id }
            (merge film { available-supply: (- available amount) })
        )
        
        (map-set token-balances
            { film-id: film-id, holder: tx-sender }
            { balance: (+ current-balance amount) }
        )
        
        (update-holder-portfolio tx-sender (to-int amount) (is-eq current-balance u0))
        
        (ok amount)
    )
)

;; Transfer tokens between holders
(define-public (transfer-tokens (film-id uint) (amount uint) (recipient principal))
    (let
        (
            (sender-balance (get balance (get-token-balance film-id tx-sender)))
            (recipient-balance (get balance (get-token-balance film-id recipient)))
            (film (unwrap! (get-film-info film-id) err-not-found))
        )
        (asserts! (get is-active film) err-film-inactive)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (>= sender-balance amount) err-insufficient-balance)
        (asserts! (not (is-eq tx-sender recipient)) err-invalid-parameters)
        
        (map-set token-balances
            { film-id: film-id, holder: tx-sender }
            { balance: (- sender-balance amount) }
        )
        
        (map-set token-balances
            { film-id: film-id, holder: recipient }
            { balance: (+ recipient-balance amount) }
        )
        
        (update-holder-portfolio tx-sender (* (to-int amount) -1) false)
        (update-holder-portfolio recipient (to-int amount) (is-eq recipient-balance u0))
        
        (ok amount)
    )
)

;; Creator deposits streaming revenue
(define-public (deposit-revenue (film-id uint) (amount uint))
    (let
        (
            (film (unwrap! (get-film-info film-id) err-not-found))
            (platform-fee (calculate-platform-fee amount))
            (net-revenue (- amount platform-fee))
            (tokens-sold (- (get total-supply film) (get available-supply film)))
            (snapshot-count (get count (default-to { count: u0 } (map-get? film-snapshot-count { film-id: film-id }))))
            (new-revenue-per-token (if (> tokens-sold u0)
                                      (+ (get revenue-per-token film) (/ net-revenue tokens-sold))
                                      (get revenue-per-token film)))
        )
        (asserts! (is-eq tx-sender (get creator film)) err-unauthorized)
        (asserts! (get is-active film) err-film-inactive)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (> tokens-sold u0) err-no-tokens)
        
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        (var-set platform-revenue (+ (var-get platform-revenue) platform-fee))
        
        (map-set films
            { film-id: film-id }
            (merge film {
                total-revenue-deposited: (+ (get total-revenue-deposited film) net-revenue),
                revenue-per-token: new-revenue-per-token
            })
        )
        
        (map-set revenue-snapshots
            { film-id: film-id, snapshot-id: (+ snapshot-count u1) }
            {
                revenue-amount: net-revenue,
                timestamp: stacks-block-height,
                revenue-per-token-at-snapshot: new-revenue-per-token
            }
        )
        
        (map-set film-snapshot-count
            { film-id: film-id }
            { count: (+ snapshot-count u1) }
        )
        
        (ok net-revenue)
    )
)

;; Token holders claim their revenue share
(define-public (claim-revenue (film-id uint))
    (let
        (
            (film (unwrap! (get-film-info film-id) err-not-found))
            (balance (get balance (get-token-balance film-id tx-sender)))
            (claimable (unwrap! (calculate-claimable-revenue film-id tx-sender) err-nothing-to-claim))
            (current-claimed (get amount (get-claimed-revenue film-id tx-sender)))
        )
        (asserts! (> balance u0) err-no-tokens)
        (asserts! (> claimable u0) err-nothing-to-claim)
        
        (try! (as-contract (stx-transfer? claimable tx-sender tx-sender)))
        
        (map-set claimed-revenue
            { film-id: film-id, holder: tx-sender }
            {
                amount: (+ current-claimed claimable),
                last-claim-at: stacks-block-height
            }
        )
        
        (map-set films
            { film-id: film-id }
            (merge film {
                total-revenue-distributed: (+ (get total-revenue-distributed film) claimable)
            })
        )
        
        (ok claimable)
    )
)

;; Creator can deactivate a film
(define-public (deactivate-film (film-id uint))
    (let
        (
            (film (unwrap! (get-film-info film-id) err-not-found))
        )
        (asserts! (is-eq tx-sender (get creator film)) err-unauthorized)
        (asserts! (get is-active film) err-film-inactive)
        
        (map-set films
            { film-id: film-id }
            (merge film { is-active: false })
        )
        
        (ok true)
    )
)

;; Contract owner can update platform fee
(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-parameters) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok new-fee)
    )
)

;; Contract owner can withdraw platform revenue
(define-public (withdraw-platform-revenue (amount uint))
    (let
        (
            (available (var-get platform-revenue))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= amount available) err-insufficient-funds)
        
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        
        (var-set platform-revenue (- available amount))
        (ok amount)
    )
)

