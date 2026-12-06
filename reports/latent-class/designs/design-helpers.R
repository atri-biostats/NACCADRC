# Helpers for the mpjlcmm design comparison (membership and trajectory shape).
#
# Sourced after the shared helper code purled from
# lcmm-clariti-model-comparison.qmd (wide_qz, age_basis, outcome_model(),
# make_templates(), check_converged(), fit_or_load(), ...), from
# reports/latent-class/.
#
# A design is named "<shape>-<re>-<memb>":
#   shape: class-specific age trajectory
#     lin  linear in age
#     ns2  natural spline, 2 df, knots at the 10/50/90th age percentiles (current)
#     ns3  natural spline, 3 df, knots at the 5/35/65/95th age percentiles
#   re: random effects
#     cur  intercept + age slope for hippocampus, memory, executive function;
#          intercept only for amyloid and tau PET (current)
#     int  intercept only for every outcome
#     rsm  intercept + age slope for memory only
#     cud  as cur, with the random slope per decade of age (age_cd = age_c / 10)
#          instead of per year: the same model, with slope (co)variances on a
#          scale closer to the intercept's (x10, x100), for a better-conditioned
#          numerical Hessian
#   memb: class-membership (multinomial logit) covariates
#     apoe    APOE group (current)
#     agelin  APOE group + age at entry (linear)
#     age     APOE group + natural spline of age at entry (3 df)
#     ageint  APOE group + spline of age at entry + APOE group x age at entry (linear)
# optionally followed by modifiers, in this order:
#   "-<uds>": UDS version of the cognitive battery (memory and executive
#   function only); uds3 = 1 for visits on a UDS v3 form (FORMVER 3 or 3.2,
#   neuropsychological battery revised March 2015)
#     uds   uds3 offset common to all classes (like retest)
#     udsk  class-specific uds3 offsets (the offset can depend on the class's
#           level of impairment)
#     udsc  uds3 plus v3entry = 1 for participants whose first cognitive
#           visit was on a v3 form, both common to all classes. v3entry
#           absorbs level differences between those entering under v3 and
#           earlier entrants (recruitment, cross-sectional calibration), so
#           uds3 is identified by the step within participants followed
#           across the change.
#   "-nwg": class-specific random-effect covariance, proportional across
#     classes (hlme nwg = TRUE: class k's is varprop_k^2 times class K's),
#     for every outcome
#   "-bm": serially correlated residual, a Brownian motion in years since
#     the participant's first visit (t_entry; hlme cor = BM(t_entry)) added to
#     the independent residual, for every outcome. Deviations from the
#     trajectory then persist between visits and accumulate with follow-up.
#   "-<te>": class-specific effect of years since the participant's first
#   visit (t_entry), for memory and executive function only. Within a
#   participant age and t_entry advance together, so the term is the
#   difference between a class's within-person rate of change and the slope
#   of its age curve, which also reflects cross-sectional differences between
#   participants entering at different ages (stage, recruitment). It is 0 at
#   the first visit, so the class age curves describe the first visit. It
#   also absorbs practice gains beyond the first retest (retest<j> is a
#   single step).
#     te   linear in t_entry
#     te2  natural spline of t_entry, 2 df (te_ns_1, te_ns_2; 0 at t_entry = 0)
#   "-teh": class-specific linear effect of t_entry for hippocampal atrophy
#     (as -te; the PET outcomes have too few repeat scans). t_entry counts
#     from the first visit of any outcome, so it is usually > 0 at the first
#     MRI.
#   "-trc": tau PET tracer offset, common to all classes: mk6240 = 1 for
#     tau scans with MK6240 (0 for flortaucipir). Absorbs what remains of
#     the tracer difference after harmonization (METATEMPORALSUVR_FTP); it
#     is identified within participants by tracer switchers and between
#     participants by the case mix of each tracer, given the model.
#   e.g. ns2-cur-age-uds, ns2-cur-age-udsc-nwg, ns2-cur-age-udsc-nwg-bm, ns2-cur-age-udsc-nwg-bm-te,
#   ns2-cur-age-udsc-nwg-bm-te2-teh. Without modifiers, no version
#   term and a common random-effect covariance (as before).
# Fits of -uds and -udsk made before 2026-11-11 coded uds3 by visit date
# (on or after 2015-03-01); 144 of 73,196 cognitive visits differ (v2 forms
# used after the change).
# The current analysis is ns2-cur-apoe (fits/mpjlcmm_K<K>.RDS).

baseline_design <- "ns2-cur-apoe"

# mpjlcmm (lcmm 2.2.2) drops a sub-model's cor time variable (here t_entry,
# -bm designs) when it stacks the sub-models' data: the variable list (nomsX)
# comes from Xnames2, which omits it, and model.matrix(~ t_entry) then fails.
# This copy adds the cor variables to that list; otherwise it is the package
# function (identical results without cor). It masks lcmm::mpjlcmm for the
# code that sources this file, but not on gridsearch() worker processes.
patch_mpjlcmm <- function() {
  f <- lcmm::mpjlcmm
  b <- body(f)
  i <- which(vapply(as.list(b), function(e) grepl("^nomsX <- unique", paste(deparse(e), collapse = "")), logical(1)))
  stopifnot("mpjlcmm patch: nomsX assignment not found (lcmm version changed?)" = length(i) == 1)
  add <- quote(nomsX <- unique(c(nomsX, unlist(lapply(longitudinal, function(x)
    if (!is.null(x$call$cor)) all.vars(x$call$cor))))))
  body(f) <- as.call(c(as.list(b)[1:i], add, as.list(b)[-(1:i)]))
  environment(f) <- asNamespace("lcmm")
  f
}
mpjlcmm <- patch_mpjlcmm()
# Fit and PPC folders. LC_FITS selects a separate set, e.g. LC_FITS=fits-ftp
# for fits on tau PET on the flortaucipir scale (designs/fits-ftp/, with PPC
# caches in designs/ppc-ftp/); unset, designs/fits/ and designs/ppc/ (ComBat tau).
design_dir <- file.path("designs", Sys.getenv("LC_FITS", "fits"))
ppc_dir <- file.path("designs", sub("^fits", "ppc", Sys.getenv("LC_FITS", "fits")))

# Age at entry: each participant's first assessment in the modeled data (any
# outcome). age0_dec is in decades from 70. The spline basis uses
# participant-level percentiles (knots at 35/65, boundary knots at 5/95), so
# it is linear beyond the ages where entry is sparse.
age0_subj <- wide_qz %>% group_by(id) %>% summarise(age0 = min(age)) %>% pull(age0)
age0_basis <- splines::ns(age0_subj, knots = quantile(age0_subj, c(0.35, 0.65)),
  Boundary.knots = quantile(age0_subj, c(0.05, 0.95)))

# UDS version indicators per row of wide_qz (memory and executive function
# only). uds3 = 1 when the visit's UDS form version (FORMVER in NACCADRC
# uds_ftldlbd, joined by NACCID and visit date) is 3 or later: the v3
# neuropsychological battery replaced most tests in March 2015. v3entry = 1
# for every row of a participant whose first memory or executive function
# visit was on a v3 form. Rows are (id, age); NACCID and the visit date come
# from ddl_qz.
# Also adds mk6240 (1 for a tau PET scan with MK6240, else 0), the tracer
# indicator of -trc designs.
add_uds_column <- function(data, ddl_qz) {
  e <- new.env()
  data("uds_ftldlbd", package = "NACCADRC", envir = e)
  formver <- as_tibble(e$uds_ftldlbd) %>%
    transmute(NACCID, DATE = as.Date(VISITDATE), FORMVER = as.numeric(as.character(FORMVER)))
  stopifnot(!anyDuplicated(select(formver, NACCID, DATE)))
  visits <- ddl_qz %>% filter(outcome %in% 4:5) %>% distinct(id, age, NACCID, DATE) %>%
    mutate(DATE = as.Date(DATE)) %>% left_join(formver, by = c("NACCID", "DATE"))
  stopifnot(nrow(visits) == nrow(distinct(visits, id, age)), !anyNA(visits$FORMVER))
  visits <- visits %>% mutate(uds3 = as.numeric(FORMVER >= 3)) %>%
    group_by(id) %>% mutate(v3entry = uds3[which.min(age)]) %>% ungroup()
  out <- data %>% select(-any_of(c("uds3", "v3entry"))) %>%
    left_join(visits %>% select(id, age, uds3), by = c("id", "age")) %>%
    left_join(visits %>% distinct(id, v3entry), by = "id") %>%
    mutate(uds3 = coalesce(uds3, 0), v3entry = coalesce(v3entry, 0))   # rows without cognition: unused
  stopifnot(nrow(out) == nrow(data))
  # tau PET tracer (-trc)
  data("taupetnpdka", package = "NACCADRC", envir = e)
  tracer <- as_tibble(e$taupetnpdka) %>%
    transmute(NACCID, DATE = as.Date(SCANDATE), TRACER = as.character(TRACER)) %>%
    distinct(NACCID, DATE, .keep_all = TRUE)
  scans <- ddl_qz %>% filter(outcome == 3) %>% distinct(id, age, NACCID, DATE) %>%
    mutate(DATE = as.Date(DATE)) %>% left_join(tracer, by = c("NACCID", "DATE"))
  stopifnot("tau scan without a tracer" = !anyNA(scans$TRACER),
    nrow(scans) == nrow(distinct(scans, id, age)))
  out <- out %>% select(-any_of("mk6240")) %>%
    left_join(scans %>% transmute(id, age, mk6240 = as.numeric(TRACER == "MK6240")), by = c("id", "age")) %>%
    mutate(mk6240 = coalesce(mk6240, 0))   # rows without tau: unused
  stopifnot(nrow(out) == nrow(data))
  out
}

# Computed once per participant and joined: mpjlcmm() requires membership
# covariates to be identical on every row of a participant, and predict()
# on the spline basis can differ in the last bits between rows.
add_membership_columns <- function(data) {
  person <- data %>% group_by(id) %>% summarise(age0 = min(age), APOE_group = first(APOE_group)) %>%
    mutate(age0_dec = (age0 - 70) / 10,
      e2_age0 = (APOE_group == "e2 carrier") * age0_dec,
      e4het_age0 = (APOE_group == "e4 heterozygote") * age0_dec,
      e4e4_age0 = (APOE_group == "e4e4") * age0_dec)
  b <- predict(age0_basis, person$age0)
  b <- matrix(as.numeric(b), nrow = nrow(b),
    dimnames = list(NULL, paste0("age0_ns_", seq_len(ncol(b)))))
  person <- bind_cols(person %>% select(-APOE_group), as_tibble(b))
  out <- data %>% select(-any_of(c(setdiff(names(person), "id"), "t_entry", "te_ns_1", "te_ns_2"))) %>%
    left_join(person, by = "id") %>%
    mutate(t_entry = age - age0,   # years since the first visit, the time of -bm (BM needs t >= 0) and -te
      age_cd = age_c / 10)         # decades: the random slope variable of -cud designs
  b <- predict(te_basis, out$t_entry)
  bind_cols(out, as_tibble(matrix(as.numeric(b), nrow = nrow(b),
    dimnames = list(NULL, paste0("te_ns_", seq_len(ncol(b)))))))
}

# Basis of -te2: natural spline of years since the first visit with the
# lower boundary knot at 0 (basis = 0 at the first visit), an interior knot
# at the median and the upper boundary knot at the 95th percentile of
# t_entry over cognitive visits after the first; linear beyond it.
te_basis <- local({
  te <- wide_qz %>% group_by(id) %>% mutate(t = age - min(age)) %>% ungroup() %>%
    filter(!is.na(Z4) | !is.na(Z5), t > 0) %>% pull(t)
  splines::ns(te, knots = median(te), Boundary.knots = c(0, unname(quantile(te, 0.95))))
})
# t_entry = te_linear[1] * te_ns_1 + te_linear[2] * te_ns_2 exactly (a
# natural spline with these knots contains the linear functions, and both
# basis functions are 0 at t_entry = 0): seeds -te2 from -te
te_linear <- local({
  t <- c(0, attr(te_basis, "knots"), attr(te_basis, "Boundary.knots")[2])
  unname(qr.solve(predict(te_basis, t), t))
})
te_terms <- function(te) switch(te, none = character(0), te = "t_entry", te2 = c("te_ns_1", "te_ns_2"))

memb_formulas <- list(
  apoe   = ~ APOE_group,
  agelin = ~ APOE_group + age0_dec,
  age    = ~ APOE_group + age0_ns_1 + age0_ns_2 + age0_ns_3,
  ageint = ~ APOE_group + age0_ns_1 + age0_ns_2 + age0_ns_3 +
    e2_age0 + e4het_age0 + e4e4_age0)

parse_design <- function(id) {
  p <- strsplit(id, "-", fixed = TRUE)[[1]]
  mods <- p[-(1:3)]
  uds <- intersect(mods, c("uds", "udsk", "udsc"))
  te <- intersect(mods, c("te", "te2"))
  if (length(p) < 3 || !p[1] %in% c("lin", "ns2", "ns3") || !p[2] %in% c("cur", "int", "rsm", "cud") ||
    !p[3] %in% names(memb_formulas) || length(uds) > 1 || length(te) > 1 ||
    !identical(mods, c(uds, if ("nwg" %in% mods) "nwg", if ("bm" %in% mods) "bm", te, if ("teh" %in% mods) "teh",
      if ("trc" %in% mods) "trc")))
    stop("Unknown design: ", id)
  list(id = id, shape = p[1], re = p[2], memb = p[3], classmb = memb_formulas[[p[3]]],
    re_scale = if (p[2] == "cud") 10 else 1,   # years per unit of the random slope variable
    uds = if (length(uds)) uds else "none", nwg = "nwg" %in% mods, bm = "bm" %in% mods,
    te = if (length(te)) te else "none", teh = "teh" %in% mods, trc = "trc" %in% mods)
}

# Names of the class-specific trajectory terms (besides the intercept)
shape_terms <- function(shape) {
  if (shape == "lin") "age_c" else paste0(shape, "_", seq_len(ncol(age_basis[[shape]])))
}

# Basis matrix for a shape at centered ages
shape_basis <- function(shape, age_c) {
  if (shape == "lin") return(matrix(age_c, dimnames = list(NULL, "age_c")))
  b <- predict(age_basis[[shape]], age_c)
  matrix(as.numeric(b), nrow = nrow(b), dimnames = list(NULL, paste0(shape, "_", seq_len(ncol(b)))))
}

# outcome_specs for a design (same columns as the shared outcome_specs)
design_outcome_specs <- function(d) {
  tibble::tribble(
    ~outcome, ~random_cur,   ~extra,
    1,        "~ 1 + age_c", "",
    2,        "~ 1",         "",
    3,        "~ 1",         "",
    4,        "~ 1 + age_c", " + retest4",
    5,        "~ 1 + age_c", " + retest5") %>%
    mutate(
      spline = d$shape,
      # rsm: random age slope for memory only (intercept only for hippocampus and executive)
      random = case_when(d$re == "int" ~ "~ 1", d$re == "rsm" & outcome != 4 ~ "~ 1",
        d$re == "cud" ~ sub("age_c$", "age_cd", random_cur), TRUE ~ random_cur),
      y = paste0("Z", outcome),
      basis_terms = paste(shape_terms(d$shape), collapse = " + "),
      cognitive = outcome %in% 4:5,
      te = case_when(cognitive & d$te != "none" ~ paste0(" + ", paste(te_terms(d$te), collapse = " + ")),
        outcome == 1 & d$teh ~ " + t_entry", TRUE ~ ""),
      extra = paste0(extra, if_else(cognitive & d$uds != "none", " + uds3", ""),
        if_else(outcome == 3 & d$trc, " + mk6240", ""),
        if_else(cognitive & d$uds == "udsc", " + v3entry", ""), te),
      fixed = paste0(y, " ~ ", basis_terms, " + SEX + EDUC", extra),
      mixture = paste0("~ ", basis_terms, if_else(cognitive & d$uds == "udsk", " + uds3", ""), te),
      nwg = d$nwg,   # used by outcome_model() for K > 1
      cor = if (d$bm) "BM(t_entry)" else "") %>%   # used by outcome_model()
    select(-cognitive, -te) %>%
    select(-random_cur)
}

# K = 1 per-outcome models and joint fit for a design's shape and random
# effects (membership plays no role at K = 1), cached under
# designs/fits/k1/<shape>-<re>/.
# udsk shares uds's K = 1 fits (and nwg plays no role at K = 1); "udsf":
# uds3 by form version (the earlier "uds" fits coded it by visit date)
k1_dir <- function(d) file.path(design_dir, "k1",
  paste(c(d$shape, d$re, switch(d$uds, none = NULL, udsc = "udsc", "udsf"), if (d$bm) "bm",
    if (d$te != "none") d$te, if (d$teh) "teh", if (d$trc) "trc"), collapse = "-"))
load_m1_design <- function(d) {
  dir.create(k1_dir(d), recursive = TRUE, showWarnings = FALSE)
  map(seq_len(nrow(outcome_specs)), function(r) {
    spec <- outcome_specs[r, ]
    fit_or_load(file.path(k1_dir(d), paste0("hlme_", spec$y, "_K1.RDS")),
      outcome_model(spec, K = 1))
  })
}
load_j1_design <- function(d, m1) {
  fit_or_load(file.path(k1_dir(d), "mpjlcmm_K1.RDS"),
    check_converged(mpjlcmm(longitudinal = m1, subject = "id", ng = 1,
      data = wide_qz, verbose = FALSE), paste0(d$id, "_K1")))
}

# Split an mpjlcmm fit's estimates into membership parameters and one block
# per outcome (each block ends with its residual SD, "stderr").
split_best <- function(fit) {
  b <- fit$best
  n_memb <- fit$Nprm[1]
  rest <- b[-seq_len(n_memb)]
  ends <- which(names(rest) == "stderr")
  starts <- c(1, head(ends, -1) + 1)
  list(memb = b[seq_len(n_memb)], blocks = map2(starts, ends, ~ rest[.x:.y]))
}

# Membership column names as mpjlcmm labels them
memb_columns <- function(classmb) {
  person <- wide_qz %>% distinct(id, .keep_all = TRUE)
  cn <- colnames(model.matrix(classmb, person))
  sub("^\\(Intercept\\)$", "intercept", cn)
}

# Starting values for design d_new at K classes from a fitted design d_old
# with the same K (class k keeps its identity):
#  - membership: old coefficients where the column exists, 0 for new columns
#    (parameters are ordered column by column, classes 1..K-1 within each);
#  - trajectories: the same shape is copied; a different shape is the least
#    squares projection of the old class curve onto the new basis, over the
#    ages at which the outcome is observed;
#  - sex, education, retest, residual SD: copied;
#  - uds3 (new in a -uds/-udsk/-udsc design): the K = 1 estimate, common or
#    for every class (m1, the design's K = 1 fits, from the global
#    environment); seeding -udsk from -uds, every class starts at the common
#    K-class offset; v3entry (new in -udsc): the K = 1 estimate;
#  - varprop (new in a -nwg design): 1, the common covariance;
#  - cor1 (new in a -bm design; the Brownian motion SD): the K = 1 estimate;
#  - time since entry terms (new in a -te/-te2 design): 0 in every class, so
#    the starting point is the seed fit; -te to -te2: the linear effect
#    written in the spline basis (te_linear), the same curve;
#  - random effects: copied by name; going from intercept + slope to
#    intercept only (for every outcome, -int, or all but memory, -rsm), the
#    intercept variance absorbs the slope variance (v1 + v3 * var(age_c)); going the other way the template's values from
#    the K = 1 fit are kept.
# templates: names of the K-class hlme templates for d_new (make_templates()).
seed_values <- function(old_fit, d_old, d_new, K, templates) {
  old <- split_best(old_fit)
  memb_cols <- memb_columns(d_new$classmb)
  memb <- unlist(map(memb_cols, function(cc) map_dbl(seq_len(K - 1), function(k) {
    nm <- paste(cc, paste0("class", k))
    if (nm %in% names(old$memb)) unname(old$memb[nm]) else 0
  })))
  blocks <- map(seq_along(templates), function(j) {
    tmpl <- get(templates[j], envir = globalenv())
    new <- tmpl$best[-seq_len(tmpl$N[1])]  # drop the template's own membership intercepts
    ob <- old$blocks[[j]]
    a <- wide_qz$age_c[!is.na(wide_qz[[outcome_specs$y[j]]])]
    X_old <- cbind(1, shape_basis(d_old$shape, a))
    X_new <- cbind(1, shape_basis(d_new$shape, a))
    old_terms <- c("intercept", shape_terms(d_old$shape))
    new_terms <- c("intercept", shape_terms(d_new$shape))
    for (k in seq_len(K)) {
      sfx <- paste0(" class", k)
      coef_old <- ob[paste0(old_terms, sfx)]
      coef_new <- if (d_old$shape == d_new$shape) coef_old else
        lm.fit(X_new, drop(X_old %*% coef_old))$coefficients
      new[paste0(new_terms, sfx)] <- coef_new
    }
    common <- setdiff(intersect(names(new), names(ob)), grep(" class\\d+$", names(new), value = TRUE))
    new[common] <- ob[common]
    # other class-specific terms present in both (e.g. te_ns_1 class2, t_entry class3)
    cls_common <- intersect(names(new), names(ob))
    cls_common <- cls_common[grepl(" class\\d+$", cls_common) &
      !sub(" class\\d+$", "", cls_common) %in% new_terms]
    new[cls_common] <- ob[cls_common]
    uds_new <- setdiff(grep("^uds3( class\\d+)?$", names(new), value = TRUE), names(ob))
    if (length(uds_new)) new[uds_new] <- if ("uds3" %in% names(ob)) ob[["uds3"]] else
      get("m1", envir = globalenv())[[j]]$best[["uds3"]]   # -uds to -udsk: each class starts at the common offset
    if ("v3entry" %in% names(new) && !"v3entry" %in% names(ob))
      new["v3entry"] <- get("m1", envir = globalenv())[[j]]$best[["v3entry"]]
    new[setdiff(grep("^varprop", names(new), value = TRUE), names(ob))] <- 1
    if ("mk6240" %in% names(new) && !"mk6240" %in% names(ob)) new["mk6240"] <- 0   # -trc: start at no offset
    if ("cor1" %in% names(new) && !"cor1" %in% names(ob))
      new["cor1"] <- get("m1", envir = globalenv())[[j]]$best[["cor1"]]
    te_new <- setdiff(grep("^(t_entry|te_ns_\\d) class\\d+$", names(new), value = TRUE), names(ob))
    new[te_new] <- 0
    if (d_old$te == "te" && d_new$te == "te2" && "t_entry class1" %in% names(ob) &&
      "te_ns_1 class1" %in% names(new)) for (k in seq_len(K)) {
      sfx <- paste0(" class", k)
      new[paste0(c("te_ns_1", "te_ns_2"), sfx)] <- ob[[paste0("t_entry", sfx)]] * te_linear
    }
    if ("varcov 3" %in% names(ob) && !"varcov 3" %in% names(new)) {   # cur to int / rsm, per outcome
      new["varcov 1"] <- ob["varcov 1"] + ob["varcov 3"] * var(a / d_old$re_scale)
    }
    if ("varcov 3" %in% names(ob) && "varcov 3" %in% names(new) && d_old$re_scale != d_new$re_scale) {
      s <- d_new$re_scale / d_old$re_scale   # cur <-> cud: same model, slope per s years
      new["varcov 2"] <- ob["varcov 2"] * s
      new["varcov 3"] <- ob["varcov 3"] * s^2
    }
    new
  })
  B <- c(memb, unlist(blocks))
  stopifnot(!anyNA(B))
  unname(B)
}

# Starting values at a different number of classes, from a converged fit of
# the same design. map gives, for each new class, the old class it copies
# (length = new K). A class that appears twice is split: each copy starts
# with half its membership share, and the copies are pushed apart (intercepts
# -/+ split_shift Z, time-since-entry terms x (1 -/+ split_scale)) so the
# optimizer does not start on the symmetric saddle. A class left out is
# dropped; its members start in whichever class their covariates favour.
#  - membership: old coefficients of the mapped class, relative to the new
#    reference class (the last), plus log(1/2) on the intercept per split copy;
#  - class-specific trajectory terms: the mapped class's values;
#  - varprop (-nwg; class K fixed at 1): the mapped classes' ratios to the new
#    reference class, with varcov rescaled to the reference class's scale;
#  - everything else (sex, education, practice, UDS, BM SD, residual SD): copied.
# classmb: the design's membership formula; templates: names of the new-K
# hlme templates (make_templates()).
seed_values_K <- function(old_fit, map, classmb, templates, split_shift = 0.2, split_scale = 0.25) {
  K_old <- old_fit$ng; K <- length(map)
  stopifnot(all(map %in% seq_len(K_old)))
  old <- split_best(old_fit)
  copies <- table(factor(map, seq_len(K_old)))
  # which copy (1, 2) each new class is of its old class, and the push for it
  copy_no <- ave(seq_along(map), map, FUN = seq_along)
  push <- ifelse(copies[map] > 1, ifelse(copy_no == 1, -1, 1), 0)
  memb_cols <- memb_columns(classmb)
  old_memb <- function(cc, m) if (m == K_old) 0 else unname(old$memb[[paste(cc, paste0("class", m))]])
  memb <- unlist(map(memb_cols, function(cc) map_dbl(seq_len(K - 1), function(k) {
    v <- old_memb(cc, map[k]) - old_memb(cc, map[K])
    if (cc == "intercept") v <- v - log(copies[[map[k]]]) + log(copies[[map[K]]])
    v
  })))
  blocks <- map(seq_along(templates), function(j) {
    tmpl <- get(templates[j], envir = globalenv())
    new <- tmpl$best[-seq_len(tmpl$N[1])]
    ob <- old$blocks[[j]]
    w_old <- c(abs(ob[paste("varprop class", seq_len(K_old - 1))]), 1)   # NA without -nwg
    for (nm in names(new)) {
      if (grepl("^varprop class \\d+$", nm)) {
        k <- as.integer(sub("^varprop class ", "", nm))
        new[[nm]] <- w_old[map[k]] / w_old[map[K]]
      } else if (grepl(" class\\d+$", nm)) {
        k <- as.integer(sub("^.* class", "", nm))
        new[[nm]] <- ob[[paste0(sub(" class\\d+$", "", nm), " class", map[k])]]
        if (push[k] != 0 && grepl("^intercept class", nm)) new[[nm]] <- new[[nm]] + push[k] * split_shift
        if (push[k] != 0 && grepl("^(t_entry|te_ns_\\d) class", nm)) new[[nm]] <- new[[nm]] * (1 + push[k] * split_scale)
      } else if (grepl("^varcov ", nm) && !is.na(w_old[1])) {
        new[[nm]] <- ob[[nm]] * w_old[map[K]]^2
      } else {
        new[[nm]] <- ob[[nm]]
      }
    }
    new
  })
  B <- c(memb, unlist(blocks))
  stopifnot(!anyNA(B))
  unname(B)
}

# Path of a design's fit: the current analysis for the baseline design
design_fit_path <- function(id, K, part = NULL) {
  if (id == baseline_design && is.null(part)) return(file.path("fits", sprintf("mpjlcmm_K%d.RDS", K)))
  file.path(design_dir, paste0(id, "_K", K, if (!is.null(part)) paste0("_", part), ".RDS"))
}

# Class-membership probabilities from a fit for new participant-level data
class_probs <- function(fit, d, K, newdata) {
  X <- model.matrix(d$classmb, newdata)
  g <- split_best(fit)$memb
  cols <- memb_columns(d$classmb)
  eta <- cbind(sapply(seq_len(K - 1), function(k) drop(X %*% g[paste(cols, paste0("class", k))])), 0)
  p <- exp(eta - apply(eta, 1, max))
  p / rowSums(p)
}

# Class mean curves (Z scale) on an age grid, at given sex and education
# values (retest = 0, uds3 = v3entry = 0: the UDS v1/v2 battery; -te
# terms 0: a participant's first visit)
class_curves <- function(fit, d, K, age, female, educ) {
  ob <- split_best(fit)$blocks
  X <- cbind(1, shape_basis(d$shape, age - age_center))
  terms <- c("intercept", shape_terms(d$shape))
  map_dfr(seq_along(ob), function(j) map_dfr(seq_len(K), function(k) {
    p <- ob[[j]]
    z <- drop(X %*% p[paste0(terms, " class", k)]) +
      p[["SEXFemale"]] * female[k] + p[["EDUC"]] * educ[k]
    tibble(outcome = outcome_specs$outcome[j], k = k, age = age, Z = z)
  }))
}
