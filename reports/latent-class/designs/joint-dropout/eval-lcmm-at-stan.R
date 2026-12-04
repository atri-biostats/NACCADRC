# mpjlcmm log-likelihood at the Stan posterior means ----
#
# Diagnostic for compare-fits.R: when the Stan fit (link = none) disagrees with
# mpjlcmm, is mpjlcmm at a local mode (the Stan means give a higher
# log-likelihood) or is the posterior spread around the mode? Evaluates the
# subsample mpjlcmm likelihood (maxiter = 0, no fitting) at the mpjlcmm
# estimates, the pooled Stan posterior mean and each chain's mean.
#
# Run from reports/latent-class/designs/joint-dropout/:
#   Rscript eval-lcmm-at-stan.R [link=none] [sample=sub]

suppressMessages({
  library(tidyverse)
  library(posterior)
})
args <- commandArgs(TRUE)
link <- if (length(args) >= 1) args[1] else "none"
sample <- if (length(args) >= 2) args[2] else "sub"
K <- 3
here <- getwd()
ids <- readRDS(file.path("data", sprintf("ids_%s.RDS", sample)))
ref <- readRDS(file.path("data", if (sample == "sub") "lcmm_ref_sub.RDS" else "lcmm_ref.RDS"))
stan <- readRDS(file.path("fits", sprintf("lcjm_%s_%s.RDS", link, sample)))
lcmm_fit <- readRDS(file.path("fits", if (sample == "sub") "lcmm_sub.RDS" else "../../fits/ns2-cur-age_K3.RDS"))

setwd(file.path("..", ".."))
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
source(file.path("designs", "design-helpers.R"))
wide_qz <- add_membership_columns(wide_qz)
educ_mean <- mean(wide_qz$EDUC)
d <- parse_design("ns2-cur-age")
outcome_specs <- design_outcome_specs(d)
m1 <- load_m1_design(d)
assign("m1", m1, envir = globalenv())
wide_qz <- wide_qz %>% filter(id %in% ids)
templates <- make_templates(K, m1)
longitudinal <- as.call(c(as.name("list"), lapply(templates, as.name)))
setwd(here)

# Stan parameters (posterior means) -> mpjlcmm best vector (variance scale, as fit$best)
has_slope <- grepl("age_c", outcome_specs$random)
to_best <- function(m) {
  b <- lcmm_fit$best
  n_memb <- lcmm_fit$Nprm[1]
  sb <- split_best(lcmm_fit)
  ends <- n_memb + cumsum(lengths(sb$blocks))
  starts <- c(n_memb + 1, head(ends, -1) + 1)
  for (k in seq_len(K - 1)) for (p in seq_along(ref$memb_cols))
    b[paste(ref$memb_cols[p], paste0("class", k))] <- m[sprintf("gamma[%d,%d]", p, k)]
  slope_j <- cumsum(has_slope)
  for (j in seq_along(starts)) {
    idx <- starts[j]:ends[j]
    nm <- names(b)[idx]
    set <- function(name, value) b[idx[nm == name]] <<- value
    for (k in seq_len(K)) {
      set(paste0("intercept class", k), m[sprintf("theta[%d,%d,1]", j, k)] - m[sprintf("beta_x[2,%d]", j)] * educ_mean)
      set(paste0("ns2_1 class", k), m[sprintf("theta[%d,%d,2]", j, k)])
      set(paste0("ns2_2 class", k), m[sprintf("theta[%d,%d,3]", j, k)])
    }
    set("SEXFemale", m[sprintf("beta_x[1,%d]", j)])
    set("EDUC", m[sprintf("beta_x[2,%d]", j)])
    rt <- grep("^retest", nm, value = TRUE)
    if (length(rt)) set(rt, m[sprintf("beta_x[3,%d]", j)])
    set("stderr", m[sprintf("sigma_y[%d]", j)])
    si <- m[sprintf("sd_int[%d]", j)]
    if (has_slope[j]) {
      ss <- m[sprintf("sd_slp[%d]", slope_j[j])]
      r <- m[sprintf("rho[%d]", slope_j[j])]
      set("varcov 1", si^2); set("varcov 2", r * si * ss); set("varcov 3", ss^2)
    } else set("varcov 1", si^2)
  }
  unname(b)
}

eval_at <- function(B) {
  f <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
    classmb = .(d$classmb), data = wide_qz, B = .(B), maxiter = 0, nproc = 1, verbose = FALSE)))
  tibble(loglik = f$loglik, n1 = sum(f$pprob$class == 1), n2 = sum(f$pprob$class == 2),
    n3 = sum(f$pprob$class == 3))
}

dr <- stan$draws
pooled <- colMeans(as_draws_matrix(dr))
chain_means <- map(seq_len(dim(dr)[2]), function(ch) colMeans(as_draws_matrix(subset_draws(dr, chain = ch))))
points <- c(list(mpjlcmm = unname(lcmm_fit$best), stan_pooled = to_best(pooled)),
  set_names(map(chain_means, to_best), paste0("stan_chain", seq_along(chain_means))))
out <- imap_dfr(points, function(B, nm) eval_at(B) %>% mutate(at = nm, .before = 1))
print(out)
