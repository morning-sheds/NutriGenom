;; NutriGenom - Synthetic Asset Contract for Personalized Nutrition Sector Exposure
;; A synthetic asset that tracks exposure to the personalized nutrition and genomics sector.
;; Users can mint, redeem, and trade synNUTRI tokens backed by collateral (STX).

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-PAUSED                (err u101))
(define-constant ERR-ZERO-AMOUNT           (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE  (err u103))
(define-constant ERR-INSUFFICIENT-COLLAT   (err u104))
(define-constant ERR-BELOW-MIN-RATIO       (err u105))
(define-constant ERR-VAULT-NOT-FOUND       (err u106))
(define-constant ERR-NOT-VAULT-OWNER       (err u107))
(define-constant ERR-LIQUIDATION-NOT-DUE   (err u108))
(define-constant ERR-ORACLE-STALE          (err u109))
(define-constant ERR-INVALID-PARAM         (err u110))
(define-constant ERR-ALREADY-INITIALIZED   (err u111))
(define-constant ERR-NOT-INITIALIZED       (err u112))
(define-constant ERR-TRANSFER-FAILED       (err u113))
(define-constant ERR-ALLOWANCE-EXCEEDED    (err u114))

;; Precision: 6 decimal places (1 synNUTRI = 1_000_000 units)
(define-constant PRECISION u1000000)

;; Collateral ratio thresholds (expressed as percentage * 100, e.g. 15000 = 150.00%)
(define-constant MIN-COLLAT-RATIO    u15000)  ;; 150% minimum collateralization
(define-constant LIQ-COLLAT-RATIO    u12000)  ;; 120% liquidation threshold
(define-constant LIQ-PENALTY         u1000)   ;; 10% liquidation penalty (basis points * 100)
(define-constant STABILITY-FEE-BPS   u50)     ;; 0.50% annual stability fee in basis points
(define-constant MINT-FEE-BPS        u25)     ;; 0.25% mint fee in basis points
(define-constant REDEEM-FEE-BPS      u25)     ;; 0.25% redeem fee in basis points
(define-constant ORACLE-STALENESS    u144)    ;; ~1 day in blocks (144 blocks ~ 24h at 10 min/block)
(define-constant BASIS-POINTS        u10000)  ;; 100.00% in basis points
(define-constant BLOCKS-PER-YEAR     u52560)  ;; approx blocks per year at 10 min/block

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var contract-initialized bool false)
(define-data-var contract-paused      bool false)
(define-data-var total-supply         uint u0)
(define-data-var total-collateral     uint u0)  ;; in uSTX
(define-data-var fee-collector        principal CONTRACT-OWNER)
(define-data-var accumulated-fees     uint u0)  ;; in uSTX

;; Oracle: price of synNUTRI in uSTX per PRECISION units
(define-data-var oracle-price         uint u1000000)  ;; default: 1 STX per synNUTRI
(define-data-var oracle-last-update   uint u0)        ;; block height of last price update
(define-data-var oracle-provider      principal CONTRACT-OWNER)

;; Vault ID counter
(define-data-var next-vault-id        uint u1)

;; ============================================================
;; FUNGIBLE TOKEN
;; ============================================================

(define-fungible-token synNUTRI)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Vault: stores collateral and minted debt per user vault
(define-map vaults
  { vault-id: uint }
  {
    owner:             principal,
    collateral-amount: uint,   ;; in uSTX
    minted-amount:     uint,   ;; in synNUTRI base units
    last-fee-block:    uint    ;; block height when stability fee was last accrued
  }
)

;; Index from owner to their vault count (one owner can have multiple vaults)
(define-map owner-vault-count
  { owner: principal }
  { count: uint }
)

;; Allowances for the fungible token (SIP-010 style)
(define-map allowances
  { owner: principal, spender: principal }
  { amount: uint }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (assert-not-paused)
  (if (var-get contract-paused)
    ERR-PAUSED
    (ok true)
  )
)

(define-private (assert-initialized)
  (if (var-get contract-initialized)
    (ok true)
    ERR-NOT-INITIALIZED
  )
)

;; Calculate collateralization ratio * 100 (returns e.g. 15000 for 150.00%)
(define-private (calc-collat-ratio (collateral-ustx uint) (minted-synnutri uint))
  (if (is-eq minted-synnutri u0)
    u99999999  ;; effectively infinite ratio when no debt
    (let (
      (price (var-get oracle-price))
      ;; collateral value in synNUTRI base units
      (collat-value (/ (* collateral-ustx PRECISION) price))
      ;; ratio = (collat-value / minted) * BASIS-POINTS
      (ratio (/ (* collat-value BASIS-POINTS) minted-synnutri))
    )
      ratio
    )
  )
)

;; Compute stability fee accrued on a vault since last-fee-block
(define-private (calc-stability-fee (minted-amount uint) (last-fee-block uint))
  (let (
    (blocks-elapsed (- stacks-block-height last-fee-block))
    ;; fee = minted * fee-bps * blocks-elapsed / (BASIS-POINTS * BLOCKS-PER-YEAR)
    (fee (/ (* (* minted-amount STABILITY-FEE-BPS) blocks-elapsed)
            (* BASIS-POINTS BLOCKS-PER-YEAR)))
  )
    fee
  )
)

;; Convert uSTX to synNUTRI base units at current oracle price
(define-private (ustx-to-synnutri (ustx-amount uint))
  (/ (* ustx-amount PRECISION) (var-get oracle-price))
)

;; Convert synNUTRI base units to uSTX at current oracle price
(define-private (synnutri-to-ustx (synnutri-amount uint))
  (/ (* synnutri-amount (var-get oracle-price)) PRECISION)
)

;; Apply a basis-point fee and return (net-amount, fee-amount)
(define-private (apply-fee (amount uint) (fee-bps uint))
  (let (
    (fee (/ (* amount fee-bps) BASIS-POINTS))
  )
    { net: (- amount fee), fee: fee }
  )
)

;; Increment and return the next vault ID
(define-private (next-id)
  (let ((id (var-get next-vault-id)))
    (var-set next-vault-id (+ id u1))
    id
  )
)

;; ============================================================
;; INITIALIZATION
;; ============================================================

(define-public (initialize (initial-price uint) (fee-collector-addr principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (not (var-get contract-initialized)) ERR-ALREADY-INITIALIZED)
    (asserts! (> initial-price u0) ERR-INVALID-PARAM)
    (var-set oracle-price initial-price)
    (var-set oracle-last-update stacks-block-height)
    (var-set fee-collector fee-collector-addr)
    (var-set contract-initialized true)
    (ok true)
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set contract-paused paused)
    (ok true)
  )
)

(define-public (set-fee-collector (new-collector principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set fee-collector new-collector)
    (ok true)
  )
)

(define-public (set-oracle-provider (new-provider principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set oracle-provider new-provider)
    (ok true)
  )
)

;; Oracle price update - callable only by the designated oracle provider
(define-public (update-price (new-price uint))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-provider)) ERR-NOT-OWNER)
    (asserts! (> new-price u0) ERR-INVALID-PARAM)
    (var-set oracle-price new-price)
    (var-set oracle-last-update stacks-block-height)
    (ok true)
  )
)

;; Withdraw accumulated protocol fees to the fee collector
(define-public (withdraw-fees)
  (let (
    (fees (var-get accumulated-fees))
    (collector (var-get fee-collector))
  )
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (> fees u0) ERR-ZERO-AMOUNT)
    (var-set accumulated-fees u0)
    (try! (as-contract (stx-transfer? fees tx-sender collector)))
    (ok fees)
  )
)

;; ============================================================
;; VAULT MANAGEMENT
;; ============================================================

;; Open a new vault by depositing STX collateral and minting synNUTRI
(define-public (open-vault (collateral-ustx uint) (mint-amount uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-initialized))
    (asserts! (> collateral-ustx u0) ERR-ZERO-AMOUNT)
    (asserts! (> mint-amount u0) ERR-ZERO-AMOUNT)
    ;; Check oracle freshness
    (asserts! (<= (- stacks-block-height (var-get oracle-last-update)) ORACLE-STALENESS)
              ERR-ORACLE-STALE)
    (let (
      (ratio (calc-collat-ratio collateral-ustx mint-amount))
      (fee-result (apply-fee mint-amount MINT-FEE-BPS))
      (net-mint (get net fee-result))
      (mint-fee (get fee fee-result))
      (vault-id (next-id))
    )
      (asserts! (>= ratio MIN-COLLAT-RATIO) ERR-BELOW-MIN-RATIO)
      ;; Transfer collateral from user to contract
      (try! (stx-transfer? collateral-ustx tx-sender (as-contract tx-sender)))
      ;; Record vault
      (map-set vaults
        { vault-id: vault-id }
        {
          owner:             tx-sender,
          collateral-amount: collateral-ustx,
          minted-amount:     mint-amount,
          last-fee-block:    stacks-block-height
        }
      )
      ;; Update owner vault count
      (let (
        (prev-count (default-to u0
          (get count (map-get? owner-vault-count { owner: tx-sender }))))
      )
        (map-set owner-vault-count
          { owner: tx-sender }
          { count: (+ prev-count u1) }
        )
      )
      ;; Mint net synNUTRI to user; mint fee units are tracked but not issued
      (try! (ft-mint? synNUTRI net-mint tx-sender))
      ;; Accumulate mint fee as STX equivalent tracked in accumulated-fees
      (var-set accumulated-fees (+ (var-get accumulated-fees) (synnutri-to-ustx mint-fee)))
      ;; Update global state
      (var-set total-supply (+ (var-get total-supply) mint-amount))
      (var-set total-collateral (+ (var-get total-collateral) collateral-ustx))
      (ok vault-id)
    )
  )
)

;; Deposit additional collateral into an existing vault
(define-public (deposit-collateral (vault-id uint) (additional-ustx uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-initialized))
    (asserts! (> additional-ustx u0) ERR-ZERO-AMOUNT)
    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (try! (stx-transfer? additional-ustx tx-sender (as-contract tx-sender)))
      (map-set vaults
        { vault-id: vault-id }
        (merge vault { collateral-amount: (+ (get collateral-amount vault) additional-ustx) })
      )
      (var-set total-collateral (+ (var-get total-collateral) additional-ustx))
      (ok true)
    )
  )
)

;; Mint additional synNUTRI from an existing vault (must remain above min ratio)
(define-public (mint-from-vault (vault-id uint) (additional-mint uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-initialized))
    (asserts! (> additional-mint u0) ERR-ZERO-AMOUNT)
    (asserts! (<= (- stacks-block-height (var-get oracle-last-update)) ORACLE-STALENESS)
              ERR-ORACLE-STALE)
    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (new-minted (+ (get minted-amount vault) additional-mint accrued-fee))
      (new-ratio (calc-collat-ratio (get collateral-amount vault) new-minted))
      (fee-result (apply-fee additional-mint MINT-FEE-BPS))
      (net-mint (get net fee-result))
      (mint-fee (get fee fee-result))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (asserts! (>= new-ratio MIN-COLLAT-RATIO) ERR-BELOW-MIN-RATIO)
      (map-set vaults
        { vault-id: vault-id }
        (merge vault {
          minted-amount:  new-minted,
          last-fee-block: stacks-block-height
        })
      )
      (try! (ft-mint? synNUTRI net-mint tx-sender))
      (var-set accumulated-fees (+ (var-get accumulated-fees) (synnutri-to-ustx mint-fee)))
      (var-set total-supply (+ (var-get total-supply) additional-mint))
      (ok true)
    )
  )
)

;; Repay synNUTRI debt and withdraw collateral (partial or full)
(define-public (repay-and-withdraw
    (vault-id uint)
    (repay-amount uint)
    (withdraw-collateral uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-initialized))
    (asserts! (<= (- stacks-block-height (var-get oracle-last-update)) ORACLE-STALENESS)
              ERR-ORACLE-STALE)
    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (total-debt (+ (get minted-amount vault) accrued-fee))
      (capped-repay (if (> repay-amount total-debt) total-debt repay-amount))
      (new-debt (- total-debt capped-repay))
      (new-collat (- (get collateral-amount vault) withdraw-collateral))
      (new-ratio (calc-collat-ratio new-collat new-debt))
      (fee-result (apply-fee withdraw-collateral REDEEM-FEE-BPS))
      (net-withdraw (get net fee-result))
      (redeem-fee (get fee fee-result))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (asserts! (<= withdraw-collateral (get collateral-amount vault)) ERR-INSUFFICIENT-COLLAT)
      (asserts! (>= (ft-get-balance synNUTRI tx-sender) capped-repay)
                ERR-INSUFFICIENT-BALANCE)
      ;; If debt remains, ensure ratio stays healthy
      (asserts! (or (is-eq new-debt u0) (>= new-ratio MIN-COLLAT-RATIO)) ERR-BELOW-MIN-RATIO)
      ;; Burn repaid synNUTRI
      (try! (ft-burn? synNUTRI capped-repay tx-sender))
      ;; Transfer net collateral to user
      (try! (as-contract (stx-transfer? net-withdraw tx-sender (get owner vault))))
      ;; Accumulate redeem fee
      (var-set accumulated-fees (+ (var-get accumulated-fees) redeem-fee))
      ;; Update or delete vault
      (if (is-eq new-debt u0)
        (map-delete vaults { vault-id: vault-id })
        (map-set vaults
          { vault-id: vault-id }
          (merge vault {
            collateral-amount: new-collat,
            minted-amount:     new-debt,
            last-fee-block:    stacks-block-height
          })
        )
      )
      (var-set total-supply
        (if (> (var-get total-supply) capped-repay)
          (- (var-get total-supply) capped-repay)
          u0
        )
      )
      (var-set total-collateral
        (if (> (var-get total-collateral) withdraw-collateral)
          (- (var-get total-collateral) withdraw-collateral)
          u0
        )
      )
      (ok { repaid: capped-repay, withdrawn: net-withdraw, fee: redeem-fee })
    )
  )
)

;; Close a vault entirely: repay all debt and withdraw all remaining collateral
(define-public (close-vault (vault-id uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-initialized))
    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (total-debt (+ (get minted-amount vault) accrued-fee))
      (collat (get collateral-amount vault))
      (fee-result (apply-fee collat REDEEM-FEE-BPS))
      (net-withdraw (get net fee-result))
      (redeem-fee (get fee fee-result))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (asserts! (>= (ft-get-balance synNUTRI tx-sender) total-debt)
                ERR-INSUFFICIENT-BALANCE)
      (try! (ft-burn? synNUTRI total-debt tx-sender))
      (try! (as-contract (stx-transfer? net-withdraw tx-sender (get owner vault))))
      (var-set accumulated-fees (+ (var-get accumulated-fees) redeem-fee))
      (map-delete vaults { vault-id: vault-id })
      (var-set total-supply
        (if (> (var-get total-supply) total-debt)
          (- (var-get total-supply) total-debt)
          u0
        )
      )
      (var-set total-collateral
        (if (> (var-get total-collateral) collat)
          (- (var-get total-collateral) collat)
          u0
        )
      )
      (ok { repaid: total-debt, withdrawn: net-withdraw })
    )
  )
)

;; ============================================================
;; LIQUIDATION
;; ============================================================

;; Liquidate an undercollateralized vault.
;; The liquidator repays the vault debt and receives collateral at a discount.
(define-public (liquidate (vault-id uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-initialized))
    (asserts! (<= (- stacks-block-height (var-get oracle-last-update)) ORACLE-STALENESS)
              ERR-ORACLE-STALE)
    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (total-debt (+ (get minted-amount vault) accrued-fee))
      (collat (get collateral-amount vault))
      (ratio (calc-collat-ratio collat total-debt))
      ;; Collateral awarded to liquidator = debt value in STX + liquidation penalty
      (debt-in-ustx (synnutri-to-ustx total-debt))
      (penalty-ustx (/ (* debt-in-ustx LIQ-PENALTY) BASIS-POINTS))
      (liquidator-collat-raw (+ debt-in-ustx penalty-ustx))
      (actual-liquidator-collat (if (> liquidator-collat-raw collat)
                                   collat
                                   liquidator-collat-raw))
      ;; Remaining collateral goes back to vault owner
      (owner-refund (if (> collat actual-liquidator-collat)
                      (- collat actual-liquidator-collat)
                      u0))
    )
      ;; Only liquidate if below liquidation threshold
      (asserts! (< ratio LIQ-COLLAT-RATIO) ERR-LIQUIDATION-NOT-DUE)
      (asserts! (>= (ft-get-balance synNUTRI tx-sender) total-debt)
                ERR-INSUFFICIENT-BALANCE)
      ;; Burn the liquidator's synNUTRI to cover the debt
      (try! (ft-burn? synNUTRI total-debt tx-sender))
      ;; Transfer discounted collateral to liquidator
      (try! (as-contract (stx-transfer? actual-liquidator-collat tx-sender tx-sender)))
      ;; Return any remaining collateral to vault owner
      (if (> owner-refund u0)
        (try! (as-contract (stx-transfer? owner-refund tx-sender (get owner vault))))
        true
      )
      ;; Delete vault
      (map-delete vaults { vault-id: vault-id })
      (var-set total-supply
        (if (> (var-get total-supply) total-debt)
          (- (var-get total-supply) total-debt)
          u0
        )
      )
      (var-set total-collateral
        (if (> (var-get total-collateral) collat)
          (- (var-get total-collateral) collat)
          u0
        )
      )
      (ok {
        vault-id:            vault-id,
        debt-repaid:         total-debt,
        collateral-received: actual-liquidator-collat,
        owner-refund:        owner-refund
      })
    )
  )
)

;; ============================================================
;; SIP-010 FUNGIBLE TOKEN INTERFACE
;; ============================================================

(define-public (transfer
    (amount uint)
    (sender principal)
    (recipient principal)
    (memo (optional (buff 34))))
  (begin
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (is-eq tx-sender sender) ERR-NOT-VAULT-OWNER)
    (try! (ft-transfer? synNUTRI amount sender recipient))
    (match memo m (begin (print m) true) true)
    (ok true)
  )
)

(define-public (transfer-from
    (amount uint)
    (sender principal)
    (recipient principal)
    (memo (optional (buff 34))))
  (let (
    (allowance-entry (default-to { amount: u0 }
      (map-get? allowances { owner: sender, spender: tx-sender })))
    (current-allowance (get amount allowance-entry))
  )
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (asserts! (>= current-allowance amount) ERR-ALLOWANCE-EXCEEDED)
    (try! (ft-transfer? synNUTRI amount sender recipient))
    (map-set allowances
      { owner: sender, spender: tx-sender }
      { amount: (- current-allowance amount) }
    )
    (match memo m (begin (print m) true) true)
    (ok true)
  )
)

(define-public (approve (spender principal) (amount uint))
  (begin
    (map-set allowances
      { owner: tx-sender, spender: spender }
      { amount: amount }
    )
    (ok true)
  )
)

(define-read-only (get-name)
  (ok "NutriGenom Synthetic")
)

(define-read-only (get-symbol)
  (ok "synNUTRI")
)

(define-read-only (get-decimals)
  (ok u6)
)

(define-read-only (get-balance (account principal))
  (ok (ft-get-balance synNUTRI account))
)

(define-read-only (get-total-supply)
  (ok (ft-get-supply synNUTRI))
)

(define-read-only (get-token-uri)
  (ok (some u"https://nutrigenom.io/token-metadata.json"))
)

;; ============================================================
;; READ-ONLY QUERIES
;; ============================================================

(define-read-only (get-oracle-price)
  (ok {
    price:       (var-get oracle-price),
    last-update: (var-get oracle-last-update),
    is-fresh:    (<= (- stacks-block-height (var-get oracle-last-update)) ORACLE-STALENESS)
  })
)

(define-read-only (get-vault (vault-id uint))
  (match (map-get? vaults { vault-id: vault-id })
    vault
    (let (
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (total-debt (+ (get minted-amount vault) accrued-fee))
      (ratio (calc-collat-ratio (get collateral-amount vault) total-debt))
    )
      (ok {
        owner:             (get owner vault),
        collateral-amount: (get collateral-amount vault),
        minted-amount:     (get minted-amount vault),
        accrued-fee:       accrued-fee,
        total-debt:        total-debt,
        collat-ratio:      ratio,
        is-liquidatable:   (< ratio LIQ-COLLAT-RATIO),
        last-fee-block:    (get last-fee-block vault)
      })
    )
    ERR-VAULT-NOT-FOUND
  )
)

(define-read-only (get-vault-collat-ratio (vault-id uint))
  (match (map-get? vaults { vault-id: vault-id })
    vault
    (let (
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (total-debt (+ (get minted-amount vault) accrued-fee))
    )
      (ok (calc-collat-ratio (get collateral-amount vault) total-debt))
    )
    ERR-VAULT-NOT-FOUND
  )
)

(define-read-only (get-protocol-stats)
  (ok {
    total-supply:     (var-get total-supply),
    total-collateral: (var-get total-collateral),
    accumulated-fees: (var-get accumulated-fees),
    oracle-price:     (var-get oracle-price),
    paused:           (var-get contract-paused),
    initialized:      (var-get contract-initialized),
    next-vault-id:    (var-get next-vault-id)
  })
)

(define-read-only (get-allowance (owner principal) (spender principal))
  (ok (default-to u0
    (get amount (map-get? allowances { owner: owner, spender: spender }))))
)

(define-read-only (estimate-mint
    (collateral-ustx uint)
    (requested-mint uint))
  (let (
    (ratio (calc-collat-ratio collateral-ustx requested-mint))
    (fee-result (apply-fee requested-mint MINT-FEE-BPS))
  )
    (ok {
      collat-ratio: ratio,
      gross-mint:   requested-mint,
      mint-fee:     (get fee fee-result),
      net-mint:     (get net fee-result),
      is-valid:     (>= ratio MIN-COLLAT-RATIO)
    })
  )
)

(define-read-only (estimate-liquidation (vault-id uint))
  (match (map-get? vaults { vault-id: vault-id })
    vault
    (let (
      (accrued-fee (calc-stability-fee (get minted-amount vault) (get last-fee-block vault)))
      (total-debt (+ (get minted-amount vault) accrued-fee))
      (collat (get collateral-amount vault))
      (ratio (calc-collat-ratio collat total-debt))
      (debt-in-ustx (synnutri-to-ustx total-debt))
      (penalty-ustx (/ (* debt-in-ustx LIQ-PENALTY) BASIS-POINTS))
      (liquidator-collat-raw (+ debt-in-ustx penalty-ustx))
      (actual-liq-collat (if (> liquidator-collat-raw collat) collat liquidator-collat-raw))
      (owner-refund (if (> collat actual-liq-collat) (- collat actual-liq-collat) u0))
    )
      (ok {
        total-debt:        total-debt,
        collat-ratio:      ratio,
        is-liquidatable:   (< ratio LIQ-COLLAT-RATIO),
        liquidator-collat: actual-liq-collat,
        owner-refund:      owner-refund,
        penalty-ustx:      penalty-ustx
      })
    )
    ERR-VAULT-NOT-FOUND
  )
)
