# Integrated PSIS-LOO for lctjm_v2 fits ----
#
# Run from reports/latent-class/latent-time/:
#   Rscript loo-integrated.R sub            # every K with fits/lctjm_K<K>_sub.RDS
#   Rscript loo-integrated.R sub 500        # thin to about 500 draws per fit
#
# The log_lik saved by lctjm_v2.stan conditions on each participant's time
# shift delta_i, a participant-specific parameter, so ordinary PSIS-LOO on it
# is unreliable (many Pareto k > 0.7). Here delta_i is integrated out by
# quadrature (lctjm_v2_intloo.stan, run as standalone generated quantities on
# the existing draws), and LOO is computed over the population parameters.
# Saves fits/loo_int_K<K>_<sample>.RDS and prints the comparison.

suppressMessages({
  library(cmdstanr)
  library(posterior)
  library(loo)
})
args <- commandArgs(trailingOnly = TRUE)
sample <- args[1]
max_draws <- if (length(args) > 1) as.integer(args[2]) else Inf

paths <- list.files("fits", pattern = sprintf("^lctjm_K\\d+_%s\\.RDS$", sample), full.names = TRUE)
Ks <- as.integer(sub(".*_K(\\d+)_.*", "\\1", paths))
gq_mod <- cmdstan_model("lctjm_v2_intloo.stan")

# quadrature grid: +-5 SD in 251 points; trapezoid weights times N(0, 1)
u <- seq(-5, 5, length.out = 251)
lw <- dnorm(u, log = TRUE) + log(c(0.5, rep(1, length(u) - 2), 0.5) * diff(u)[1])
lw <- lw - log(sum(exp(lw)))

loos <- list()
for (q in seq_along(Ks)) {
  K <- Ks[q]
  fit <- readRDS(paths[q])
  sd <- c(readRDS(file.path("data", sprintf("standata_K%d_%s.RDS", K, sample))),
    list(G = length(u), u = u, lw = lw))
  pars <- c("alpha", "beta_s", "beta_x", "gamma", "sigma_delta", "delta_raw", "sigma_y", "tau")
  # zero-size parameters (gamma when K = 1) have no output columns
  has <- sapply(pars, function(p) any(startsWith(fit$metadata()$variables, paste0(p, "[")) |
    fit$metadata()$variables == p))
  draws <- fit$draws(pars[has])
  n_iter <- niterations(draws)
  if (n_iter * nchains(draws) > max_draws) {
    draws <- thin_draws(draws, ceiling(n_iter * nchains(draws) / max_draws))
  }
  t0 <- Sys.time()
  gq <- gq_mod$generate_quantities(fitted_params = draws, data = sd,
    parallel_chains = nchains(draws), seed = 1)
  ll <- gq$draws("log_lik_int", format = "draws_array")
  loos[[paste0("K", K)]] <- loo(ll, r_eff = relative_eff(exp(ll)))
  saveRDS(loos[[paste0("K", K)]], file.path("fits", sprintf("loo_int_K%d_%s.RDS", K, sample)))
  message(sprintf("K = %d: %d draws, %s; Pareto k > 0.7 for %d participants",
    K, ndraws(draws), format(round(Sys.time() - t0, 1)),
    sum(pareto_k_values(loos[[paste0("K", K)]]) > 0.7)))
}
print(loo_compare(loos))
print(sapply(loos, function(l) round(l$estimates[, "Estimate"], 1)))
