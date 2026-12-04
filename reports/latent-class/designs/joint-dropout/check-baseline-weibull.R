# Crude check: do observed baseline memory and executive scores predict dropout? ----
#
# Weibull (survreg) models of time to dropout on the first observed memory (Z4)
# and executive function (Z5) scores, with the hazard covariates of
# lcjm_dropout.stan (age at entry per decade, female), then adding the mpjlcmm
# modal class and education. Shows how much of each score's crude association
# is between-class (absorbed by the class-specific baselines of the joint
# model) and how much is left within class, as the re_entry_int / re_int links
# estimate. Dropout is interval censored (T_lo, T] as in the joint model;
# death is censored (cause-specific hazard).
#
# Run from reports/latent-class/designs/joint-dropout/:
#   Rscript check-baseline-weibull.R [sample]     # sample = full (default) or sub
#
# Prints hazard ratios per SD of each score (HR = exp(-coef / scale)), 90%
# intervals, and the number of participants with both scores. Saves
# fits/baseline_weibull_<sample>.RDS.

suppressMessages({library(survival); library(splines)})
args <- commandArgs(trailingOnly = TRUE)
sample <- if (length(args) >= 1) args[1] else "full"
stopifnot(sample %in% c("full", "sub"))

sd0 <- readRDS(file.path("data", sprintf("standata_%s.RDS", sample)))
ids <- readRDS(file.path("data", sprintf("ids_%s.RDS", sample)))
ref <- readRDS(file.path("data", if (sample == "sub") "lcmm_ref_sub.RDS" else "lcmm_ref.RDS"))
dropout <- readRDS(file.path("data", "dropout.RDS"))
entry <- dropout$entry[match(ids, dropout$id)]
memory <- match("Z4", ref$outcomes); executive <- match("Z5", ref$outcomes)

# first observed score of outcome j per participant, and its lag after entry
first_score <- function(j) {
  out <- data.frame(y = rep(NA_real_, sd0$N), lag = NA_real_)
  for (i in seq_len(sd0$N)) for (b in sd0$subj_block_start[i]:sd0$subj_block_end[i]) {
    n <- sd0$block_start[b]:sd0$block_end[b]
    if (sd0$outcome[n[1]] != j) next
    first <- n[which.min(sd0$age_c[n])]
    out$y[i] <- sd0$Y[first]
    out$lag[i] <- sd0$age_c[first] + ref$age_center - entry[i]
  }
  out
}
mem <- first_score(memory); exe <- first_score(executive)
educ_col <- match("educ_c", colnames(sd0$X_obs))
educ <- sapply(seq_len(sd0$N), function(i) sd0$X_obs[sd0$block_start[sd0$subj_block_start[i]], educ_col])

d <- data.frame(
  id = ids, T = sd0$T, T_lo = sd0$T_lo, event = sd0$event,
  age0_dec = sd0$W[, 1], female = sd0$W[, 2], educ = educ,
  memory = as.vector(scale(mem$y)), executive = as.vector(scale(exe$y)),
  lag_mem = mem$lag, lag_exe = exe$lag,
  class = factor(ref$class$class[match(ids, ref$class$id)]))
# dropout in (T_lo, T]; T_lo = 0 is left censoring at T; death and active
# participants censored at T
d$left <- ifelse(d$event == 1, ifelse(d$T_lo > 0, d$T_lo, NA), d$T)
d$right <- ifelse(d$event == 1, d$T, NA)

cat(sprintf("%s: %d participants; memory score %d, executive %d, both %d; dropouts %d, deaths %d\n",
  sample, nrow(d), sum(!is.na(d$memory)), sum(!is.na(d$executive)),
  sum(!is.na(d$memory) & !is.na(d$executive)), sum(d$event == 1), sum(d$event == 2)))
cat("Lag of first score after entry (years):\n")
print(rbind(memory = quantile(d$lag_mem, c(0, .5, .75, .9, 1), na.rm = TRUE),
  executive = quantile(d$lag_exe, c(0, .5, .75, .9, 1), na.rm = TRUE)), digits = 2)
cat("Scores are standardized; HR is per SD higher score.\n")
print(aggregate(cbind(memory, executive) ~ class, d, mean), digits = 2)

# complete cases for every model, so the models are comparable
cc <- d[complete.cases(d[, c("memory", "executive", "class", "educ")]), ]
forms <- list(
  memory          = ~ memory + age0_dec + female,
  executive       = ~ executive + age0_dec + female,
  both            = ~ memory + executive + age0_dec + female,
  both_class      = ~ memory + executive + age0_dec + female + class,
  both_class_educ = ~ memory + executive + age0_dec + female + class + educ,
  class_only      = ~ age0_dec + female + class)

hr_table <- function(fit, name) {
  b <- coef(fit); se <- sqrt(diag(vcov(fit)))[names(b)]
  # delta method for log HR = -b / scale
  V <- vcov(fit); ls <- log(fit$scale)
  out <- lapply(setdiff(names(b), "(Intercept)"), function(v) {
    g <- setNames(rep(0, ncol(V)), colnames(V))
    g[v] <- -1 / fit$scale; g["Log(scale)"] <- b[v] / fit$scale
    lhr <- -b[[v]] / fit$scale; s <- sqrt(drop(t(g) %*% V %*% g))
    data.frame(model = name, term = v, HR = exp(lhr), lo90 = exp(lhr - 1.645 * s), hi90 = exp(lhr + 1.645 * s))
  })
  do.call(rbind, out)
}

fits <- lapply(forms, function(f)
  survreg(update(f, Surv(left, right, type = "interval2") ~ .), data = cc, dist = "weibull"))
tab <- do.call(rbind, Map(hr_table, fits, names(fits)))
rownames(tab) <- NULL
cat(sprintf("\nWeibull hazard ratios, %d complete cases (90%% intervals)\n", nrow(cc)))
print(tab, digits = 3)
cat("\nAIC:\n"); print(sapply(fits, AIC), digits = 6)

# within-class check: score effects separately by class
cat("\nScore HRs within each class (age, sex adjusted):\n")
by_class <- do.call(rbind, lapply(levels(cc$class), function(k) {
  f <- survreg(Surv(left, right, type = "interval2") ~ memory + executive + age0_dec + female,
    data = cc[cc$class == k, ], dist = "weibull")
  x <- hr_table(f, paste("class", k)); x[x$term %in% c("memory", "executive"), ]
}))
rownames(by_class) <- NULL
print(by_class, digits = 3)

# sensitivity: first scores within a year of entry
near <- cc[cc$lag_mem <= 1 & cc$lag_exe <= 1, ]
cat(sprintf("\nSensitivity, both first scores within 1 year of entry (%d participants):\n", nrow(near)))
sens <- do.call(rbind, Map(function(f, nm) hr_table(
  survreg(update(f, Surv(left, right, type = "interval2") ~ .), data = near, dist = "weibull"), nm),
  forms[c("both", "both_class")], c("both", "both_class")))
rownames(sens) <- NULL
print(sens[sens$term %in% c("memory", "executive"), ], digits = 3)

# EB deviation and occasion residual ----
#
# Split each first score, at the mpjlcmm estimates, into
#   expected level  class curve at that age + covariates (not linked in the
#                 joint model: only class and the hazard's W enter it)
#   EB deviation  E[b0 + b1 * age_c | data, class]   (what re_entry_int links)
#   occasion residual  score - class curve - covariates - EB deviation
# averaged over the mpjlcmm posterior class probabilities (longitudinal data
# and membership model, no dropout). Components are on the outcome scale, so
# their per-unit HRs compare with exp(alpha) of re_entry_int.
theta <- array(NA, c(sd0$J, sd0$K, sd0$Q))
for (j in seq_len(sd0$J)) theta[j, , ] <- ref$theta[[j]]
eb_split <- function(i) {
  eta <- c(sd0$X_pi[i, ] %*% ref$gamma, 0)
  ll <- eta - max(eta) - log(sum(exp(eta - max(eta))))
  comp <- array(0, c(sd0$K, 3, 2), dimnames = list(NULL, c("lev", "eb", "res"), c("memory", "executive")))
  for (b in sd0$subj_block_start[i]:sd0$subj_block_end[i]) {
    n <- sd0$block_start[b]:sd0$block_end[b]; j <- sd0$outcome[n[1]]; s <- sd0$slope_index[j]
    Z <- if (s) cbind(1, sd0$age_c[n]) else matrix(1, length(n))
    Sig <- if (s) matrix(c(ref$sd_int[j]^2, rep(ref$rho[s] * ref$sd_int[j] * ref$sd_slp[s], 2), ref$sd_slp[s]^2), 2) else
      matrix(ref$sd_int[j]^2)
    V <- ref$sigma_y[j]^2 * diag(length(n)) + Z %*% Sig %*% t(Z)
    Vi <- solve(V); ldet <- determinant(V)$modulus
    first <- which.min(sd0$age_c[n])
    for (k in seq_len(sd0$K)) {
      r <- sd0$Y[n] - sd0$X_obs[n, , drop = FALSE] %*% ref$beta_x[, j] - sd0$X_shape[n, , drop = FALSE] %*% theta[j, k, ]
      ll[k] <- ll[k] - 0.5 * (length(n) * log(2 * pi) + ldet + drop(t(r) %*% Vi %*% r))
      if (j %in% c(memory, executive)) {
        eb <- drop(Z[first, , drop = FALSE] %*% Sig %*% t(Z) %*% Vi %*% r)
        comp[k, , if (j == memory) "memory" else "executive"] <- c(sd0$Y[n[first]] - r[first], eb, r[first] - eb)
      }
    }
  }
  p <- exp(ll - max(ll)); p <- p / sum(p)
  c(apply(comp, 2:3, function(x) sum(p * x)))   # lev_mem, eb_mem, res_mem, lev_exe, eb_exe, res_exe
}
split <- t(sapply(seq_len(sd0$N), eb_split))
colnames(split) <- c("lev_mem", "eb_mem", "res_mem", "lev_exe", "eb_exe", "res_exe")
split[is.na(d$memory), 1:3] <- NA; split[is.na(d$executive), 4:6] <- NA
stopifnot(all.equal(rowSums(split[, 1:3]), mem$y), all.equal(rowSums(split[, 4:6]), exe$y))
d <- cbind(d[, setdiff(names(d), colnames(split))], split)
cc <- d[complete.cases(d[, c("memory", "executive", "class", "educ")]), ]
cat("\nSD of the components (outcome scale):\n")
print(sapply(cc[, colnames(split)], sd), digits = 3)
cat("Correlations:\n"); print(cor(cc[, colnames(split)]), digits = 2)

forms_split <- list(
  eb_class        = ~ eb_mem + eb_exe + age0_dec + female + class,
  res_class       = ~ res_mem + res_exe + age0_dec + female + class,
  split_class     = ~ eb_mem + res_mem + eb_exe + res_exe + age0_dec + female + class,
  split_class_ed  = ~ eb_mem + res_mem + eb_exe + res_exe + age0_dec + female + class + educ,
  # expected level: does it recover the gap to both_class (raw scores)?
  lev_split_class = ~ lev_mem + eb_mem + res_mem + lev_exe + eb_exe + res_exe + age0_dec + female + class,
  # or does a class-specific age effect in the hazard do as well?
  split_classxage = ~ eb_mem + res_mem + eb_exe + res_exe + female + class * age0_dec,
  split_classxns  = ~ eb_mem + res_mem + eb_exe + res_exe + female + class * ns(age0_dec, 2),
  split_classxns_ed = ~ eb_mem + res_mem + eb_exe + res_exe + female + class * ns(age0_dec, 2) + educ,
  raw_classxns    = ~ memory + executive + female + class * ns(age0_dec, 2))
fits_split <- lapply(forms_split, function(f)
  survreg(update(f, Surv(left, right, type = "interval2") ~ .), data = cc, dist = "weibull"))
tab_split <- do.call(rbind, Map(hr_table, fits_split, names(fits_split)))
tab_split <- tab_split[grepl("^(lev|eb|res)_|age0_dec", tab_split$term), ]
tab_split$sd <- sapply(cc[, colnames(split)], sd)[tab_split$term]
tab_split$HR_perSD <- tab_split$HR^tab_split$sd
tab_split$lo90_SD <- tab_split$lo90^tab_split$sd; tab_split$hi90_SD <- tab_split$hi90^tab_split$sd
rownames(tab_split) <- NULL
cat("\nWeibull HRs per unit (outcome scale, comparable to exp(alpha)) and per SD of each component:\n")
print(tab_split, digits = 3)
cat("AIC (both_class for reference):\n")
print(c(both_class = AIC(fits$both_class), sapply(fits_split, AIC)), digits = 7)
# re_entry_int for comparison
f_re <- file.path("fits", "lcjm_re_entry_int_sub.RDS")
if (file.exists(f_re)) {
  a <- readRDS(f_re)$summary; a <- a[grepl("^alpha\\[[12]\\]", a$variable), ]
  cat("\nre_entry_int sub, entry deviation exp(alpha) per unit (memory, executive):\n")
  print(data.frame(term = c("memory", "executive"), HR = exp(a$mean), lo90 = exp(a$q5), hi90 = exp(a$q95)), digits = 3)
}

saveRDS(list(sample = sample, data = d, fits = fits, hr = tab, by_class = by_class, sensitivity = sens,
    fits_split = fits_split, hr_split = tab_split),
  file.path("fits", sprintf("baseline_weibull_%s.RDS", sample)))
