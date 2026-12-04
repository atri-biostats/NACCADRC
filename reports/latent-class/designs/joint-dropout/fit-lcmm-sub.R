# mpjlcmm ns2-cur-age K = 3 on the development subsample ----
#
# The reference for validating lcjm_dropout.stan (link = none) on the same
# participants: the full-data mpjlcmm fit differs from a subsample fit by
# sampling variation and by the subsample's class stratification, so it
# cannot validate the Stan model on its own.
#
# Run from reports/latent-class/designs/joint-dropout/ after prep-data.R:
#   nohup Rscript fit-lcmm-sub.R > fits/lcmm_sub.log 2>&1 &
#   Rscript fit-lcmm-sub.R --check    # log-likelihood at the starting values only
# Starts from the full-data fit (designs/fits/ns2-cur-age_K3.RDS). Writes
# fits/lcmm_sub.RDS and data/lcmm_ref_sub.RDS (its estimates in the Stan
# parametrization; compare-fits.R sub uses it in place of data/lcmm_ref.RDS).

suppressMessages(library(tidyverse))
check_only <- "--check" %in% commandArgs(TRUE)
K <- 3
here <- getwd()
ids_sub <- readRDS(file.path("data", "ids_sub.RDS"))
ref_full <- readRDS(file.path("data", "lcmm_ref.RDS"))

setwd(file.path("..", ".."))
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
source(file.path("designs", "design-helpers.R"))   # age-at-entry basis from all participants
wide_qz <- add_membership_columns(wide_qz)
educ_mean <- mean(wide_qz$EDUC)                     # centering used in the Stan data
d <- parse_design("ns2-cur-age")
outcome_specs <- design_outcome_specs(d)
fit_full <- readRDS(design_fit_path(d$id, K))
m1 <- load_m1_design(d)                             # cached full-data K = 1 fits (template starting values only)
assign("m1", m1, envir = globalenv())
wide_qz <- wide_qz %>% filter(id %in% ids_sub)
templates <- make_templates(K, m1)                  # templates on the subsample
longitudinal <- as.call(c(as.name("list"), lapply(templates, as.name)))
B <- unname(fit_full$best)
setwd(here)

fit <- eval(bquote(mpjlcmm(longitudinal = .(longitudinal), subject = "id", ng = .(K),
  classmb = .(d$classmb), data = wide_qz, B = .(B), maxiter = .(if (check_only) 0 else 200),
  nproc = .(if (check_only) 1 else 4), verbose = !check_only)))
if (check_only) {
  message(sprintf("Subsample: %d participants; log-likelihood at the full-data estimates %.2f",
    fit$ns, fit$loglik))
  quit(save = "no")
}
message(sprintf("Subsample fit: conv = %d, log-likelihood %.2f, %d iterations", fit$conv, fit$loglik, fit$niter))
dir.create("fits", showWarnings = FALSE)
saveRDS(fit, file.path("fits", "lcmm_sub.RDS"))

# estimates in the Stan parametrization (as in prep-data.R)
bl <- split_best(fit)$blocks
has_slope <- grepl("age_c", outcome_specs$random)
vc <- map(bl, function(p) p[grepl("^varcov", names(p))])
g <- split_best(fit)$memb
ref <- ref_full
ref$theta <- map(bl, function(p) t(sapply(seq_len(K), function(k)
  c(p[[paste0("intercept class", k)]] + p[["EDUC"]] * educ_mean,
    p[[paste0("ns2_1 class", k)]], p[[paste0("ns2_2 class", k)]]))))
ref$beta_x <- sapply(bl, function(p) {
  rt <- grep("^retest", names(p), value = TRUE)
  c(p[["SEXFemale"]], p[["EDUC"]], if (length(rt)) p[[rt]] else 0)
})
ref$gamma <- sapply(seq_len(K - 1), function(k) unname(g[paste(ref_full$memb_cols, paste0("class", k))]))
ref$sigma_y <- sapply(bl, function(p) abs(p[["stderr"]]))
ref$sd_int <- sapply(vc, function(v) sqrt(v[1]))
ref$sd_slp <- unlist(map(vc[has_slope], function(v) sqrt(v[3])))
ref$rho <- unlist(map(vc[has_slope], function(v) v[2] / sqrt(v[1] * v[3])))
ref$class <- tibble(id = fit$pprob$id, class = fit$pprob$class)
ref$loglik <- fit$loglik
saveRDS(ref, file.path("data", "lcmm_ref_sub.RDS"))
print(table(class = fit$pprob$class))
