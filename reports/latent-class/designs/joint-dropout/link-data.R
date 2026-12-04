# Stan data and initial values for one dropout link ----
#
# Sourced by fit-lcjm-dropout.R, continue-lcjm-dropout.R, compare-fits.R and
# ppc-dropout.R.
#   none, class, re      memory and executive function random effects sampled
#                        (re: hazard on their standardized intercepts at age
#                        73 and slopes)
#   none_int, class_int  every outcome's random effects integrated out exactly,
#                        no z: the same likelihood as mpjlcmm (none_int) and
#                        mpjlcmm with a class-specific dropout submodel
#                        (class_int, with interval censoring)
#   re_int               hazard on the current value of the memory and
#                        executive function deviations from the class curve,
#                        b0 + b1 * (centered age now); random effects
#                        integrated out (Gauss-Hermite over the participant's
#                        conditional distribution)
#   re_entry_int         hazard on the deviations at entry, b0 + b1 * (centered
#                        age at entry), and the slopes b1; integrated out
#   abs_entry_int        hazard on the absolute memory and executive function
#                        values at entry: expected level (class curve at entry
#                        age + sex, education) plus the deviation; integrated out

links <- c("none", "none_int", "class", "class_int", "re", "re_int", "re_entry_int", "abs_entry_int")
link_base <- function(link) sub("^abs$", "re", sub("(_entry)?_int$", "", link))
link_integrated <- function(link) endsWith(link, "_int")
assoc_labels <- list(
  re = c("Memory intercept (per SD)", "Executive intercept (per SD)", "Memory slope (per SD)",
    "Executive slope (per SD)"),
  re_int = c("Memory, current deviation", "Executive, current deviation"),
  re_entry_int = c("Memory, deviation at entry", "Executive, deviation at entry",
    "Memory, slope (per year)", "Executive, slope (per year)"),
  abs_entry_int = c("Memory, value at entry", "Executive, value at entry"))

# Gauss-Hermite (standard normal) and Gauss-Legendre ([0, 1]) rules by
# Golub-Welsch
gauss_hermite <- function(n) {
  J <- matrix(0, n, n)
  if (n > 1) for (i in 1:(n - 1)) J[i, i + 1] <- J[i + 1, i] <- sqrt(i)
  e <- eigen(J, symmetric = TRUE)
  list(z = e$values, w = e$vectors[1, ]^2)
}
gauss_legendre01 <- function(n) {
  J <- matrix(0, n, n)
  if (n > 1) for (i in 1:(n - 1)) J[i, i + 1] <- J[i + 1, i] <- i / sqrt(4 * i^2 - 1)
  e <- eigen(J, symmetric = TRUE)
  list(u = (e$values + 1) / 2, w = e$vectors[1, ]^2)
}

# centered age at entry (time 0 of the dropout time scale) per Stan index
entry_age_c <- function(sample) {
  ids <- readRDS(file.path("data", sprintf("ids_%s.RDS", sample)))
  dropout <- readRDS(file.path("data", if (endsWith(sample, "_plus1")) "dropout_plus1.RDS" else "dropout.RDS"))
  age_center <- readRDS(file.path("data", "lcmm_ref.RDS"))$age_center
  dropout$entry[match(ids, dropout$id)] - age_center
}

# trajectory basis and covariates (retest = 0) at entry, per Stan index
entry_design <- function(standata, age0_c) {
  ref <- readRDS(file.path("data", "lcmm_ref.RDS"))
  X_obs0 <- standata$X_obs[standata$block_start[standata$subj_block_start], , drop = FALSE]
  X_obs0[, match("retest", ref$x_cols)] <- 0
  list(X_shape0 = unname(cbind(1, splines:::predict.ns(ref$age_basis, age0_c))), X_obs0 = unname(X_obs0))
}

link_data <- function(standata, link, sample, n_gh = if (link %in% c("re_entry_int", "abs_entry_int")) 9 else 5,
                      n_gl = 10) {
  base <- link_base(link)
  standata$use_surv <- as.integer(base != "none")
  standata$use_assoc <- as.integer(base == "re")
  standata$assoc_type <- switch(link, re_int = 1L, re_entry_int = 2L, abs_entry_int = 3L, 0L)
  standata$age0_c <- entry_age_c(sample)
  stopifnot(!anyNA(standata$age0_c))
  standata[c("X_shape0", "X_obs0")] <- entry_design(standata, standata$age0_c)
  gh <- gauss_hermite(n_gh); gl <- gauss_legendre01(n_gl)
  standata$n_gh <- n_gh; standata$gh_z <- gh$z; standata$gh_logw <- log(gh$w)
  standata$n_gl <- n_gl; standata$gl_u <- gl$u; standata$gl_w <- gl$w
  if (link_integrated(link)) standata$sampled[] <- 0L
  if (link %in% c("none_int", "class_int")) {
    standata$A <- 0L
    standata$assoc_outcome <- integer(0)
    standata$assoc_slope <- integer(0)
  } else if (link %in% c("re_int", "abs_entry_int")) {
    keep <- standata$assoc_slope == 0      # memory and executive function, once each
    standata$A <- sum(keep)
    standata$assoc_outcome <- standata$assoc_outcome[keep]
    standata$assoc_slope <- standata$assoc_slope[keep]
  }
  standata
}

link_inits <- function(inits, link, A) {
  if (!link_integrated(link)) return(inits)
  lapply(inits, function(x) {
    x <- x[setdiff(names(x), c("z", "alpha"))]
    if (link_base(link) == "re") x$alpha <- rep(0.05, A)
    x
  })
}

link_pars <- function(link) {
  base <- link_base(link)
  c("theta", "beta_x", "gamma", "sigma_y", "sd_int", "sd_slp", "rho",
    if (base != "none") c("log_lambda", "log_rho", "beta_w"), if (base == "re") "alpha")
}
