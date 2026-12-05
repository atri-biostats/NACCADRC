#' Case-mix-weighted equipercentile linking across batches
#'
#' Puts a measure collected in several batches (e.g. PET tracers or scanners)
#' on the scale of a reference batch by matching quantiles. Before matching,
#' each non-reference batch is weighted so its case mix matches the reference
#' batch on covariates that do not depend on the measure itself (e.g. age,
#' diagnosis, amyloid status). Without this step, linking (like ComBat or
#' matching means and SDs) treats differences in who was measured in each
#' batch as measurement bias.
#'
#' For each non-reference batch:
#' 1. One observation per participant is used to estimate the map (the
#'    earliest, if `id` and `time` are given).
#' 2. Weights are the odds of belonging to the reference batch, from a
#'    logistic regression of reference vs batch on `covariates`, trimmed at
#'    the `trim` quantiles and scaled to mean 1.
#' 3. Weighted quantiles of the batch at probabilities `p` are paired with
#'    unweighted quantiles of the reference and joined by a monotone (Hyman)
#'    spline. Beyond the outermost pairs the map extends linearly, with the
#'    slope of the outer `tail` fraction of the pairs.
#' 4. The map is applied to every observation in the batch.
#'
#' This is equipercentile linking (Kolen and Brennan 2014), as used for
#' amyloid PET tracers by NoDiM (Properzi et al. 2019), with the groups made
#' comparable by weighting, in the spirit of post-stratification
#' (frequency-estimation) equipercentile equating for nonequivalent groups
#' (Kolen and Brennan 2014, ch. 5). NoDiM matches distributions estimated by
#' two-component Gaussian mixtures and assumes the same share of amyloid
#' positivity in each sample; here quantiles are empirical and the case-mix
#' weights take the place of that assumption.
#'
#' @param y Numeric measure.
#' @param batch Batch of each observation (coerced to character).
#' @param ref The reference batch; its values are returned unchanged.
#' @param covariates Optional data frame of case-mix covariates, one row per
#'   observation. Factors and characters are used as categorical, with `NA` as
#'   its own level ("Missing"). Numeric columns must have no `NA` among the
#'   observations used for estimation; consider [cut()] them into groups.
#'   Covariates with a single level in a comparison are dropped. `NULL` gives
#'   unweighted equipercentile linking.
#' @param id,time Optional participant ID and observation time (anything
#'   [order()] accepts); with both, only each participant's earliest
#'   observation in a batch is used to estimate that batch's map.
#' @param p Probabilities at which quantiles are matched.
#' @param tail Fraction of quantile pairs at each end used for the slope of
#'   linear extrapolation.
#' @param trim Quantiles at which weights are trimmed.
#' @param min_n Batches with fewer participants are left `NA` (with a
#'   warning).
#' @return A numeric vector on the reference scale, with attribute `linking`:
#'   a list with `reference`, `maps` (a function per batch that maps new
#'   values to the reference scale), `pairs` (the quantile pairs, weighted
#'   and unweighted) and `weights` (per batch: participants, effective sample
#'   size of the weights, largest weight, covariates used).
#' @references
#' Properzi MJ, Buckley RF, Chhatwal JP, Donohue MC, Lois C, Mormino EC,
#' Johnson KA, Sperling RA, Schultz AP (2019). Nonlinear Distributional
#' Mapping (NoDiM) for harmonization across amyloid-PET radiotracers.
#' *NeuroImage*, 186, 446--454. \doi{10.1016/j.neuroimage.2018.11.019}
#'
#' Kolen MJ, Brennan RL (2014). *Test Equating, Scaling, and Linking: Methods
#' and Practices*, 3rd ed. Springer. \doi{10.1007/978-1-4939-0317-7}
#' (equipercentile equating; frequency estimation/post-stratification for
#' groups that differ in composition).
#'
#' Hyman JM (1983). Accurate monotonicity preserving cubic interpolation.
#' *SIAM Journal on Scientific and Statistical Computing*, 4(4), 645--654.
#' \doi{10.1137/0904045}
#' @seealso [harmonize_tau()]
#' @examples
#' set.seed(1)
#' n <- 400
#' batch <- rep(c("A", "B"), each = n)
#' sick <- c(rbinom(n, 1, 0.5), rbinom(n, 1, 0.2))  # batch B is healthier
#' y <- ifelse(batch == "A", 1 + sick, 2 * (0.8 + sick)) + rnorm(2 * n, 0, 0.1)
#' y_ref <- equipercentile_link(y, batch, "A",
#'   covariates = data.frame(sick = factor(sick)))
#' tapply(y_ref, list(batch, sick), mean)
#' @export
equipercentile_link <- function(y, batch, ref, covariates = NULL, id = NULL,
  time = NULL, p = seq(0.01, 0.99, by = 0.01), tail = 0.10,
  trim = c(0.01, 0.99), min_n = 50) {

  n <- length(y)
  batch <- as.character(batch)
  stopifnot(is.numeric(y), length(batch) == n, ref %in% batch)
  if (!is.null(covariates)) {
    covariates <- as.data.frame(covariates)
    stopifnot(nrow(covariates) == n)
    for (v in names(covariates)) {
      x <- covariates[[v]]
      if (is.character(x) || is.logical(x)) x <- factor(x)
      if (is.factor(x) && anyNA(x)) {
        x <- factor(x, levels = c(levels(x), "Missing"))
        x[is.na(x)] <- "Missing"
      }
      covariates[[v]] <- x
    }
  }

  ok <- !is.na(y) & !is.na(batch)
  est <- ok
  if (!is.null(id) && !is.null(time)) {
    o <- order(id, batch, time)
    first <- logical(n)
    first[o] <- !duplicated(data.frame(id, batch)[o, ])
    est <- ok & first & !is.na(time)
  }

  wquantile <- function(v, w, prob) {
    o <- order(v); v <- v[o]; w <- w[o]
    pos <- (cumsum(w) - w / 2) / sum(w)
    stats::approx(pos, v, prob, rule = 2, ties = "ordered")$y
  }
  make_map <- function(xq, yq) {
    keep <- !duplicated(xq)
    xq <- xq[keep]; yq <- cummax(yq[keep])
    k <- length(xq); m <- max(2, ceiling(tail * k))
    f_in <- stats::splinefun(xq, yq, method = "hyman")
    lo <- (yq[m] - yq[1]) / (xq[m] - xq[1])
    hi <- (yq[k] - yq[k - m + 1]) / (xq[k] - xq[k - m + 1])
    function(x) {
      out <- f_in(pmin(pmax(x, xq[1]), xq[k]))
      out[!is.na(x) & x < xq[1]] <- yq[1] + lo * (x[!is.na(x) & x < xq[1]] - xq[1])
      out[!is.na(x) & x > xq[k]] <- yq[k] + hi * (x[!is.na(x) & x > xq[k]] - xq[k])
      out
    }
  }

  is_ref <- est & batch == ref
  q_ref <- wquantile(y[is_ref], rep(1, sum(is_ref)), p)
  out <- rep(NA_real_, n)
  out[ok & batch == ref] <- y[ok & batch == ref]
  maps <- list(); pairs <- list(); wsum <- list()

  for (b in setdiff(unique(batch[ok]), ref)) {
    in_b <- est & batch == b
    if (sum(in_b) < min_n) {
      warning("equipercentile_link: batch ", b, " has ", sum(in_b),
        " participants (< min_n); left NA")
      next
    }
    w <- rep(1, sum(in_b)); covs <- character(0)
    if (!is.null(covariates)) {
      rows <- in_b | is_ref
      d <- droplevels(covariates[rows, , drop = FALSE])
      covs <- names(d)[vapply(d, function(x)
        if (is.factor(x)) nlevels(x) > 1 else stats::var(x) > 0, logical(1))]
      if (any(vapply(d[covs], anyNA, logical(1))))
        stop("equipercentile_link: numeric covariates have NA; cut() them into groups")
      if (length(covs)) {
        d$.is_ref <- batch[rows] == ref
        fit <- stats::glm(stats::reformulate(covs, ".is_ref"),
          family = stats::binomial, data = d)
        pr <- stats::fitted(fit)[!d$.is_ref]
        w <- pr / (1 - pr)
        w <- pmin(pmax(w, stats::quantile(w, trim[1])), stats::quantile(w, trim[2]))
        w <- w / mean(w)
      }
    }
    q_b <- wquantile(y[in_b], w, p)
    maps[[b]] <- make_map(q_b, q_ref)
    sel <- ok & batch == b
    out[sel] <- maps[[b]](y[sel])
    pairs[[b]] <- data.frame(batch = b, p = p, q_batch = q_b,
      q_batch_unweighted = wquantile(y[in_b], rep(1, sum(in_b)), p),
      q_reference = q_ref)
    wsum[[b]] <- data.frame(batch = b, n = sum(in_b), n_reference = sum(is_ref),
      ess = sum(w)^2 / sum(w^2), max_weight = max(w),
      covariates = paste(covs, collapse = " + "))
  }

  attr(out, "linking") <- list(reference = ref, maps = maps,
    pairs = do.call(rbind, c(pairs, make.row.names = FALSE)),
    weights = do.call(rbind, c(wsum, make.row.names = FALSE)))
  out
}

#' Tau PET meta-temporal SUVR on the flortaucipir scale
#'
#' Applies [equipercentile_link()] to meta-temporal SUVR in [taupetnpdka],
#' with tracer as the batch and flortaucipir as the reference. SCAN/CLARiTI
#' and legacy (SCAN MP) scans are pooled within tracer: in NACC 75, change
#' across a pipeline switch matched ordinary scan-to-scan change for both
#' tracers. Case-mix covariates, none of which depend on tau PET:
#' * age at scan (groups: <60, 60--64, ..., 80--84, 85+), from `BIRTHDATE`;
#' * sex (`NACCSEX`) and APOE e4 count (`NACCNE4S`);
#' * UDS diagnosis (`NACCUDSD`; normal, MCI/impaired, dementia, other) at the
#'   visit nearest the scan, within 18 months;
#' * amyloid PET Centiloids (<12, 12--23, 24--49, 50--79, 80+) at the scan
#'   nearest the tau scan, within 2 years. Centiloids are already on a common
#'   scale across amyloid tracers.
#'
#' Missing covariates are their own category. The map is estimated from each
#' participant's first scan with each tracer and applied to all scans.
#'
#' @references
#' Properzi MJ, Buckley RF, Chhatwal JP, Donohue MC, Lois C, Mormino EC,
#' Johnson KA, Sperling RA, Schultz AP (2019). Nonlinear Distributional
#' Mapping (NoDiM) for harmonization across amyloid-PET radiotracers.
#' *NeuroImage*, 186, 446--454. \doi{10.1016/j.neuroimage.2018.11.019}
#'
#' Kolen MJ, Brennan RL (2014). *Test Equating, Scaling, and Linking: Methods
#' and Practices*, 3rd ed. Springer. \doi{10.1007/978-1-4939-0317-7}
#' (equipercentile equating; frequency estimation/post-stratification for
#' groups that differ in composition).
#'
#' Hyman JM (1983). Accurate monotonicity preserving cubic interpolation.
#' *SIAM Journal on Scientific and Statistical Computing*, 4(4), 645--654.
#' \doi{10.1137/0904045}
#' @seealso [equipercentile_link()]
#' @param tau [taupetnpdka], with `TRACER` coded by name.
#' @param amyloid [amyloidpetgaain].
#' @param uds [uds_ftldlbd], with `NACCUDSD` coded by name and `BIRTHDATE`.
#' @param ... Passed to [equipercentile_link()].
#' @return `tau` with `METATEMPORALSUVR_FTP` after `METATEMPORALSUVR`, and
#'   attribute `linking` from [equipercentile_link()].
#' @examples
#' \dontrun{
#' data(taupetnpdka); data(amyloidpetgaain); data(uds_ftldlbd)
#' tau <- harmonize_tau(taupetnpdka, amyloidpetgaain, uds_ftldlbd)
#' attr(tau, "linking")$weights
#' }
#' @export
harmonize_tau <- function(tau, amyloid, uds, ...) {
  tau0 <- tau
  tau <- as.data.frame(tau); amyloid <- as.data.frame(amyloid); uds <- as.data.frame(uds)
  scan_date <- as.Date(tau$SCANDATE)

  # value of `col` at the record of the same participant nearest each scan
  nearest <- function(y, date_col, col, max_days) {
    y <- y[!is.na(y[[date_col]]) & !is.na(y[[col]]), c("NACCID", date_col, col)]
    x <- data.frame(.row = seq_len(nrow(tau)), NACCID = tau$NACCID, .date = scan_date)
    m <- merge(x, y, by = "NACCID")
    m$.gap <- abs(as.numeric(as.Date(m[[date_col]]) - m$.date))
    m <- m[!is.na(m$.gap) & m$.gap <= max_days, ]
    m <- m[order(m$.row, m$.gap), ]
    m <- m[!duplicated(m$.row), ]
    out <- y[[col]][0][rep(NA_integer_, nrow(tau))]
    out[m$.row] <- m[[col]]
    out
  }
  first_value <- function(col, keep) {
    v <- uds[[col]]
    u <- uds[!is.na(v) & as.character(v) %in% keep, c("NACCID", col)]
    u <- u[!duplicated(u$NACCID), ]
    as.character(u[[col]])[match(tau$NACCID, u$NACCID)]
  }

  birth <- uds[!is.na(uds$BIRTHDATE), c("NACCID", "BIRTHDATE")]
  birth <- birth[!duplicated(birth$NACCID), ]
  age <- as.numeric(scan_date - as.Date(birth$BIRTHDATE[match(tau$NACCID, birth$NACCID)])) / 365.25
  dx <- as.character(nearest(uds, "VISITDATE", "NACCUDSD", 548))
  cl <- nearest(amyloid, "SCANDATE", "CENTILOIDS", 730)

  covariates <- data.frame(
    age = cut(age, c(-Inf, 60, 65, 70, 75, 80, 85, Inf), right = FALSE),
    sex = first_value("NACCSEX", c("Male", "Female", "1", "2")),
    e4 = first_value("NACCNE4S", c("0", "1", "2")),
    dx = ifelse(is.na(dx), NA,
      ifelse(dx == "Normal cognition", "Normal",
        ifelse(dx %in% c("Impaired-not-MCI", "MCI"), "MCI/impaired",
          ifelse(dx == "Dementia", "Dementia", "Other")))),
    amyloid = cut(cl, c(-Inf, 12, 24, 50, 80, Inf), right = FALSE))

  y <- tau$METATEMPORALSUVR
  y[!is.na(y) & y <= 0] <- NA
  ftp <- equipercentile_link(y, as.character(tau$TRACER), "Flortaucipir",
    covariates = covariates, id = tau$NACCID, time = scan_date, ...)

  # add the column after METATEMPORALSUVR, keeping the class of `tau`
  vars <- setdiff(names(tau0), "METATEMPORALSUVR_FTP")
  pos <- match("METATEMPORALSUVR", vars)
  new_order <- c(vars[seq_len(pos)], "METATEMPORALSUVR_FTP", vars[-seq_len(pos)])
  if (inherits(tau0, "data.table")) {
    tau0 <- data.table::copy(tau0)
    data.table::set(tau0, j = "METATEMPORALSUVR_FTP", value = as.numeric(ftp))
    data.table::setcolorder(tau0, new_order)
  } else {
    tau0$METATEMPORALSUVR_FTP <- as.numeric(ftp)
    tau0 <- tau0[new_order]
  }
  attr(tau0, "linking") <- attr(ftp, "linking")
  tau0
}
