// Integrated per-participant log likelihood for lctjm_v2.stan, for
// leave-one-participant-out cross-validation (integrated PSIS-LOO).
//
// Used only with standalone generated quantities on draws from a fitted
// lctjm_v2 model (cmdstanr $generate_quantities()): the data, parameters,
// and transformed parameters blocks match lctjm_v2.stan, plus a grid for
// integrating each participant's time shift.
//
//   log_lik_int[i] = log  integral  sum_k pi_ik p(y_i | class k, delta, theta)
//                                    N(delta | 0, sigma_delta) d delta
//
// computed by quadrature on a fixed grid of standardized points u_g
// (delta_g = sigma_delta * u_g) with log weights lw_g (trapezoid rule times
// the standard normal density, normalized to sum to 1). Integrating delta_i
// out removes the participant-specific parameter, so PSIS-LOO over the
// remaining population parameters is well behaved, unlike LOO on the
// conditional log likelihood (log_lik in lctjm_v2.stan), which conditions
// on delta_i.

functions {
  real block_lpdf_cs(real sum_r, real sum_r2, int m, real sigma, real tau) {
    real s2 = square(sigma);
    real t2 = square(tau);
    real d = s2 + m * t2;
    return -0.5 * (m * log(2 * pi()) + (m - 1) * log(s2) + log(d)
                   + (sum_r2 - t2 / d * square(sum_r)) / s2);
  }
}

data {
  // same as lctjm_v2.stan
  int<lower=1> N;
  int<lower=1> J;
  int<lower=1> K;
  int<lower=1> Nobs;
  int<lower=1> Nblock;
  int<lower=0> P;
  int<lower=1> P_pi;
  vector[Nobs] Y;
  vector[Nobs] t;
  array[Nobs] int<lower=1, upper=J> outcome;
  matrix[Nobs, P] X_obs;
  array[Nblock] int<lower=1, upper=Nobs> block_start;
  array[Nblock] int<lower=1, upper=Nobs> block_end;
  array[N] int<lower=1, upper=Nblock> subj_block_start;
  array[N] int<lower=1, upper=Nblock> subj_block_end;
  matrix[N, P_pi] X_pi;
  matrix[J, K] alpha_mean;
  real<lower=0> alpha_sd;
  matrix<lower=0>[J, K] beta_s_mean;
  real<lower=0> beta_s_sd;
  matrix[P, J] beta_x_mean;
  real<lower=0> beta_x_sd;
  matrix[P_pi, K > 1 ? K - 1 : 0] gamma_mean;
  real<lower=0> gamma_sd;
  real<lower=0> sigma_delta_scale;
  real<lower=0> sigma_y_scale;
  real<lower=0> tau_scale;
  int<lower=1> grainsize;
  int<lower=0, upper=1> save_subject_gq;

  // quadrature grid for delta (standardized)
  int<lower=1> G;
  vector[G] u;
  vector[G] lw;
}

parameters {
  matrix[J, K] alpha;
  matrix<lower=0>[J, K] beta_s;
  matrix[P, J] beta_x;
  matrix[P_pi, K > 1 ? K - 1 : 0] gamma;
  real<lower=0> sigma_delta;
  vector[N] delta_raw;
  vector<lower=0>[J] sigma_y;
  vector<lower=0>[J] tau;
}

transformed parameters {
  vector[N] delta = sigma_delta * delta_raw;
}

generated quantities {
  vector[N] log_lik_int;
  {
    vector[G] dg = sigma_delta * u;
    matrix[N, K] log_pi;
    if (K == 1) {
      log_pi = rep_matrix(0, N, 1);
    } else {
      matrix[N, K] eta = append_col(X_pi * gamma, rep_vector(0, N));
      for (i in 1:N) log_pi[i] = log_softmax(eta[i]')';
    }
    for (i in 1:N) {
      matrix[G, K] lp;
      for (k in 1:K) lp[, k] = lw + log_pi[i, k];
      for (b in subj_block_start[i]:subj_block_end[i]) {
        int n1 = block_start[b];
        int n2 = block_end[b];
        int m = n2 - n1 + 1;
        int j = outcome[n1];
        vector[m] e = Y[n1:n2] - X_obs[n1:n2] * col(beta_x, j);
        for (k in 1:K) {
          real bk = beta_s[j, k];
          // residual at delta = 0, then closed-form sums over the delta grid
          vector[m] a = e - alpha[j, k] - bk * t[n1:n2];
          real A = sum(a);
          real B = dot_self(a);
          for (g in 1:G) {
            real sum_r = A - m * bk * dg[g];
            real sum_r2 = B - 2 * bk * dg[g] * A + m * square(bk * dg[g]);
            lp[g, k] += block_lpdf_cs(sum_r, sum_r2, m, sigma_y[j], tau[j]);
          }
        }
      }
      log_lik_int[i] = log_sum_exp(to_vector(lp));
    }
  }
}
