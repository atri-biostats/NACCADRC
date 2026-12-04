# Prepare data and initial values for lcjm_dropout.stan ----
#
# Run from reports/latent-class/designs/joint-dropout/:
#   Rscript prep-data.R            # interval-censored dropout (main analysis)
#   Rscript prep-data.R plus1      # sensitivity: dropout at last seen + 1 year
#
# Writes to data/:
#   standata_<sample>.RDS   Stan data (link switches set to 0; fit-lcjm-dropout.R sets them)
#   inits_<sample>.RDS      one list per chain, at the mpjlcmm ns2-cur-age K = 3 fit
#   ids_<sample>.RDS        participant id for each Stan index i
#   dropout.RDS             participant-level dropout times and their ingredients
# for sample = "full" (all participants) and "sub" (development subsample of
# 1,500, stratified by the mpjlcmm modal class, at least 150 per class). With
# plus1, files are suffixed _plus1 (standata_sub_plus1.RDS, ...), and the
# sample name passed to fit-lcjm-dropout.R is then e.g. sub_plus1.
#
# Longitudinal and membership parts are those of the mpjlcmm design
# ns2-cur-age (designs/design-helpers.R): class-specific 2-df spline
# trajectories, sex, education and retest effects shared across classes,
# random intercept + age slope for hippocampal atrophy, memory and executive
# function and random intercept for amyloid and tau PET (independent across
# outcomes, common to all classes), membership on APOE group + natural spline
# of age at entry. Rerun after designs/fits/ns2-cur-age_K3.RDS changes (stage D
# keeps the best of the seeded run and the random searches).
#
# Dropout (time to leaving the study), on years since entry (first
# assessment of any modeled outcome):
# Dropout means the end of clinical (UDS) follow-up, the visits at which
# cognition is tested; imaging after it stays in the longitudinal data.
#   last seen   = last PHC diagnostic visit (L); entry if that visit precedes
#                 entry (4 participants scanned years after their last
#                 visit); the last modeled assessment if no PHC visit date is
#                 usable (4 participants)
#   active      = last seen within 2 years of the end of follow-up in these
#                 data (2024-12-31); censored then (or at last seen, if later).
#                 The PHC release is dated 04/2026, but its diagnostic visits
#                 run through 2024: 99% of participants' last visits are on or
#                 before 2024-12-31. PHC visit ages that imply a date after
#                 the release (4 participants, inconsistent with the birth
#                 date) are ignored.
#   dropped out = otherwise. The departure is interval-censored: after last
#                 seen L and by the next expected visit U = L + the
#                 participant's median gap between PHC diagnostic visits (at
#                 least 1 year; 1 year with a single visit). A death with a
#                 known date (autopsied participants only) in (L, U] is an
#                 exact event; other deaths count as dropout.
#                 plus1: exact event at L + 1 year, or at death if earlier.
# Event codes in the Stan data: 0 censored at T, 1 interval-censored in
# (T_lo, T_hi], 2 exact at T.

suppressMessages({
  library(tidyverse)
})

K <- 3
design_id <- "ns2-cur-age"
n_chains <- 4
n_sub <- 1500
min_per_class <- 150
freeze_date <- as.Date("2024-12-31")   # end of PHC diagnostic follow-up
release_date <- as.Date("2026-04-30")  # PHC release 042026
active_window <- 2                     # years
min_interval <- 1                      # years, minimum next-visit window
event_time <- if (length(commandArgs(TRUE))) commandArgs(TRUE)[1] else "interval"
stopifnot(event_time %in% c("interval", "plus1"))
sfx <- if (event_time == "plus1") "_plus1" else ""
set.seed(20261108)

# Shared setup from the mpjlcmm analysis (run from reports/latent-class/) ----
here <- getwd()
setwd(file.path("..", ".."))
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
source(file.path("designs", "design-helpers.R"))
wide_qz <- add_membership_columns(wide_qz)
d <- parse_design(design_id)
outcome_specs <- design_outcome_specs(d)
fit0 <- readRDS(design_fit_path(design_id, K))
pkg_data <- file.path("..", "..", "data")
load(file.path(pkg_data, "phc_demographics_diagnosis.rda"))
load(file.path(pkg_data, "phc_neuropath.rda"))
setwd(here)
dir.create("data", showWarnings = FALSE)

J <- nrow(outcome_specs)
educ_mean <- mean(wide_qz$EDUC)
has_slope <- as.integer(grepl("age_c", outcome_specs$random))
slope_index <- cumsum(has_slope) * has_slope   # 0 = no random slope
S <- sum(has_slope)
# random effects sampled for the outcomes in the dropout association (memory,
# executive function); integrated out for the others
sampled <- as.integer(outcome_specs$y %in% c("Z4", "Z5"))
R <- sum(sampled + sampled * has_slope)

# Dropout times ----
ids_all <- sort(unique(wide_qz$id))
key <- ddl %>% distinct(id, NACCID, BIRTHDATE)
stopifnot(!anyDuplicated(key$id))
last_dx <- phc_demographics_diagnosis %>%
  inner_join(key, by = "NACCID") %>%
  filter(BIRTHDATE + PHC_Age_Diagnosis * 365.25 <= release_date) %>%
  group_by(NACCID) %>%
  summarise(last_dx = max(PHC_Age_Diagnosis, na.rm = TRUE), .groups = "drop")
visit_gap <- phc_demographics_diagnosis %>%
  inner_join(key, by = "NACCID") %>%
  filter(BIRTHDATE + PHC_Age_Diagnosis * 365.25 <= release_date) %>%
  arrange(NACCID, PHC_Age_Diagnosis) %>% group_by(NACCID) %>%
  mutate(gap = PHC_Age_Diagnosis - lag(PHC_Age_Diagnosis)) %>%
  summarise(median_gap = median(gap[gap > 0.05], na.rm = TRUE), .groups = "drop")
death <- phc_neuropath %>% filter(!is.na(PHC_AgeDeath)) %>% group_by(NACCID) %>%
  summarise(age_death = min(PHC_AgeDeath), .groups = "drop")
dropout <- wide_qz %>% group_by(id) %>%
  summarise(entry = min(age), last_outcome = max(age), .groups = "drop") %>%
  left_join(key, by = "id") %>%
  left_join(last_dx, by = "NACCID") %>%
  left_join(visit_gap, by = "NACCID") %>%
  left_join(death, by = "NACCID") %>%
  mutate(
    last_seen = coalesce(pmax(last_dx, entry), last_outcome),
    age_freeze = as.numeric(freeze_date - BIRTHDATE) / 365.25,
    dropped = age_freeze - last_seen > active_window,
    upper = last_seen + pmax(coalesce(median_gap, min_interval), min_interval),
    death_in_window = dropped & !is.na(age_death) & age_death <= upper,
    exact_time = pmax(age_death, last_seen + 0.01))
dropout <- if (event_time == "interval") {
  dropout %>% mutate(
    event = case_when(!dropped ~ 0L, death_in_window ~ 2L, TRUE ~ 1L),
    T = case_when(event == 0L ~ pmax(age_freeze, last_seen), event == 2L ~ exact_time, TRUE ~ upper) - entry,
    T_lo = if_else(event == 1L, last_seen - entry, 0))
} else {
  dropout %>% mutate(
    event = if_else(dropped, 2L, 0L),
    T = if_else(dropped, pmin(last_seen + 1, coalesce(exact_time, Inf)), pmax(age_freeze, last_seen)) - entry,
    T_lo = 0)
}
dropout <- dropout %>% arrange(id)
stopifnot(all(dropout$id == ids_all), all(dropout$T > 0), !anyNA(dropout$T),
  all(dropout$T_lo < dropout$T))
saveRDS(dropout, file.path("data", paste0("dropout", sfx, ".RDS")))
message(sprintf("Dropout (%s): %d of %d participants (%.0f%%): %d interval-censored, %d exact; %d censored",
  event_time, sum(dropout$event > 0), nrow(dropout), 100 * mean(dropout$event > 0),
  sum(dropout$event == 1), sum(dropout$event == 2), sum(dropout$event == 0)))
if (event_time == "interval") message(sprintf("Next-visit window U - L: median %.2f years, 90th percentile %.2f",
  median((dropout$T - dropout$T_lo)[dropout$event == 1]), quantile((dropout$T - dropout$T_lo)[dropout$event == 1], 0.9)))

# Long data, sorted by participant, outcome, age ----
long <- wide_qz %>%
  select(id, age, age_c, ns2_1, ns2_2, SEX, EDUC, retest4, retest5, all_of(outcome_specs$y)) %>%
  pivot_longer(all_of(outcome_specs$y), names_to = "y", values_to = "Y") %>%
  filter(!is.na(Y)) %>%
  mutate(j = match(y, outcome_specs$y),
    female = as.numeric(SEX == "Female"), educ_c = EDUC - educ_mean,
    retest = case_when(y == "Z4" ~ retest4, y == "Z5" ~ retest5, TRUE ~ 0))
x_cols <- c("female", "educ_c", "retest")
shape_cols <- c("ns2_1", "ns2_2")
person_all <- wide_qz %>% distinct(id, .keep_all = TRUE) %>% arrange(id)
memb_cols <- memb_columns(d$classmb)

make_standata <- function(ids) {
  dd <- long %>% filter(id %in% ids) %>% mutate(i = match(id, ids)) %>% arrange(i, j, age)
  blocks <- dd %>% mutate(n = row_number()) %>% group_by(i, j) %>%
    summarise(start = min(n), end = max(n), .groups = "drop") %>% mutate(b = row_number())
  subj <- blocks %>% group_by(i) %>% summarise(start = min(b), end = max(b), .groups = "drop")
  stopifnot(nrow(subj) == length(ids), all(subj$i == seq_along(ids)))
  person <- person_all %>% slice(match(ids, id))
  X_pi <- model.matrix(d$classmb, person)
  dr <- dropout %>% slice(match(ids, id))
  W <- cbind(age0_dec = person$age0_dec, female = as.numeric(person$SEX == "Female"))
  list(
    N = length(ids), J = J, K = K, S = S, Nobs = nrow(dd), Nblock = nrow(blocks),
    P = length(x_cols), Q = 1 + length(shape_cols), P_pi = ncol(X_pi), P_w = ncol(W),
    Y = dd$Y, age_c = dd$age_c, outcome = dd$j,
    X_obs = as.matrix(dd[, x_cols]), X_shape = cbind(1, as.matrix(dd[, shape_cols])),
    block_start = blocks$start, block_end = blocks$end,
    subj_block_start = subj$start, subj_block_end = subj$end,
    slope_index = slope_index, sampled = sampled,
    X_pi = unname(X_pi),
    T = dr$T, T_lo = dr$T_lo, event = dr$event, W = unname(W),
    # association of the dropout hazard with the random effects (per SD):
    # memory and executive function intercepts and slopes
    A = 4, assoc_outcome = match(c("Z4", "Z5", "Z4", "Z5"), outcome_specs$y),
    assoc_slope = c(0L, 0L, 1L, 1L),
    use_surv = 0L, use_assoc = 0L,
    grainsize = max(1L, length(ids) %/% 200L), save_subject_gq = 1L)
}

# Initial values at the mpjlcmm fit ----
blocks0 <- split_best(fit0)$blocks
theta0 <- map(seq_len(J), function(j) {
  p <- blocks0[[j]]
  t(sapply(seq_len(K), function(k)
    c(p[[paste0("intercept class", k)]] + p[["EDUC"]] * educ_mean,
      p[[paste0("ns2_1 class", k)]], p[[paste0("ns2_2 class", k)]])))   # K x Q
})
beta_x0 <- sapply(blocks0, function(p) {
  rt <- grep("^retest", names(p), value = TRUE)
  c(p[["SEXFemale"]], p[["EDUC"]], if (length(rt)) p[[rt]] else 0)
})
sigma_y0 <- sapply(blocks0, function(p) abs(p[["stderr"]]))
vc0 <- map(blocks0, function(p) p[grepl("^varcov", names(p))])
sd_int0 <- sapply(vc0, function(v) sqrt(v[1]))
sd_slp0 <- unlist(map(vc0[has_slope == 1], function(v) sqrt(v[3])))
rho0 <- unlist(map(vc0[has_slope == 1], function(v) v[2] / sqrt(v[1] * v[3])))
g <- split_best(fit0)$memb
gamma0 <- sapply(seq_len(K - 1), function(k) unname(g[paste(memb_cols, paste0("class", k))]))
# dropout hazard: exponential rate by mpjlcmm modal class
cls0 <- tibble(id = fit0$pprob$id, k = fit0$pprob$class) %>% inner_join(dropout, by = "id") %>%
  group_by(k) %>% summarise(rate = sum(event > 0) / sum(if_else(event == 1, (T_lo + T) / 2, T)), .groups = "drop") %>%
  arrange(k)
message("Dropout rate per year by mpjlcmm class: ", paste(sprintf("%.3f", cls0$rate), collapse = ", "))

# theta as a J x K x Q array: cmdstanr reads arrays of matrices from R
# arrays, not from lists of matrices
theta_init <- function() {
  a <- array(0, c(J, K, ncol(theta0[[1]])))
  for (j in seq_len(J)) a[j, , ] <- theta0[[j]] + rnorm(length(theta0[[j]]), 0, 0.02)
  a
}
make_inits <- function(N) map(seq_len(n_chains), function(ch) list(
  theta = theta_init(),
  beta_x = beta_x0, gamma = gamma0,
  sigma_y = sigma_y0, sd_int = sd_int0, sd_slp = sd_slp0,
  rho = pmin(pmax(rho0, -0.9), 0.9),
  z = matrix(rnorm(N * R, 0, 0.1), N, R),
  log_lambda = log(cls0$rate), log_rho = rep(0, K),
  beta_w = rep(0, 2), alpha = rep(0, 4)))

# Development subsample, stratified by the mpjlcmm modal class
strata <- tibble(id = fit0$pprob$id, k = fit0$pprob$class)
sizes <- count(strata, k) %>% mutate(take = pmin(n, pmax(min_per_class, round(n_sub * n / sum(n)))))
ids_sub <- strata %>% inner_join(sizes, by = "k") %>% group_by(k) %>%
  group_modify(~ slice_sample(.x, n = first(.x$take))) %>% ungroup() %>% pull(id) %>% sort()

for (sample in c("full", "sub")) {
  ids <- if (sample == "full") ids_all else ids_sub
  sd <- make_standata(ids)
  saveRDS(sd, file.path("data", sprintf("standata_%s%s.RDS", sample, sfx)))
  saveRDS(make_inits(length(ids)), file.path("data", sprintf("inits_%s%s.RDS", sample, sfx)))
  saveRDS(ids, file.path("data", sprintf("ids_%s%s.RDS", sample, sfx)))
  message(sprintf("%s: N = %d, Nobs = %d, Nblock = %d, dropout events = %d",
    sample, sd$N, sd$Nobs, sd$Nblock, sum(sd$event > 0)))
}

# mpjlcmm reference values in the Stan parametrization (compare-fits.R)
saveRDS(list(theta = theta0, beta_x = beta_x0, gamma = gamma0, sigma_y = sigma_y0,
  sd_int = sd_int0, sd_slp = sd_slp0, rho = rho0,
  class = tibble(id = fit0$pprob$id, class = fit0$pprob$class),
  x_cols = x_cols, memb_cols = memb_cols, outcomes = outcome_specs$y,
  age_basis = age_basis$ns2, age_center = age_center, loglik = fit0$loglik),
  file.path("data", "lcmm_ref.RDS"))

# Participant groups for the dropout-aware predictive checks (ppc-dropout.R)
dxv <- ddl %>% distinct(id, age, Dx)
first_dem <- dxv %>% filter(Dx == "Dementia") %>% group_by(id) %>% summarise(age_dem = min(age))
ppc_groups <- wide_qz %>% group_by(id) %>%
  summarise(n_mem = sum(!is.na(Z4)), span = max(age) - min(age), .groups = "drop") %>%
  left_join(dxv %>% group_by(id) %>% slice_max(age, n = 1, with_ties = FALSE) %>% select(id, last_dx = Dx), by = "id") %>%
  left_join(first_dem, by = "id") %>%
  left_join(wide_qz %>% filter(!is.na(Z4)) %>% group_by(id) %>% summarise(last_mem = max(age)), by = "id") %>%
  left_join(dropout %>% select(id, event), by = "id") %>%
  transmute(id,
    `Cognitive tests` = cut(n_mem, c(-1, 1, 3, 6, Inf), labels = c("0-1", "2-3", "4-6", "7+")),
    `Follow-up (years)` = cut(span, c(-1, 1, 3, 6, Inf), labels = c("<1", "1-3", "3-6", "6+")),
    `Last diagnosis` = case_when(last_dx == "Normal cognition" ~ "Normal", last_dx == "Dementia" ~ "Dementia",
      TRUE ~ "Impaired/MCI"),
    `Dementia and testing` = case_when(is.na(age_dem) ~ "No dementia diagnosis",
      !is.na(last_mem) & last_mem > age_dem + 0.5 ~ "Dementia, tested after",
      TRUE ~ "Dementia, not tested after"),
    `Clinical follow-up` = c("Still followed", "Dropped out", "Died (autopsy)")[event + 1])
if (event_time == "interval") saveRDS(ppc_groups, file.path("data", "ppc-groups.RDS"))
