// LCTJM v2: latent-class, latent-time joint model for J outcomes, K classes.
//
// For participant i in class k, observation n of outcome j at age t_n
// (centered at a reference age):
//
//   Y_n = alpha[j, k] + beta_s[j, k] * (t_n + delta_i)   class trajectory
//         + X_obs[n] * beta_x[, j]                        covariates (sex,
//                                                         education, retest)
//         + u_ij                                          random intercept
//         + e_n,
//
//   delta_i ~ N(0, sigma_delta)     latent time shift (years), shared by all
//                                   of participant i's outcomes
//   u_ij    ~ N(0, tau_j)           participant-by-outcome random intercept,
//                                   integrated out analytically
//   e_n     ~ N(0, sigma_y_j)
//   P(c_i = k) = softmax(X_pi[i] * gamma)[k], class K the reference.
//
// Differences from lctjm_general.stan:
//   - No ordering or zero-intercept constraints for class labels. Chains are
//     initialized at, and class-specific priors centered on, a converged
//     mpjlcmm fit (see prep-data.R), so all chains start from the same
//     labeling; label switching is checked after fitting instead.
//   - Covariates are observation-level (X_obs), so the practice-effect
//     indicator (retest) can enter; there is no intercept column, since
//     alpha[j, k] carries each class's level.
//   - Outcome-specific random intercepts u_ij, marginalized: each block of a
//     participant's observations of one outcome is multivariate normal with
//     compound-symmetric covariance sigma_y_j^2 I + tau_j^2 11'. Without them,
//     stable individual differences (reserve, head size) would be pushed into
//     delta.
//   - No case weights.
//   - Likelihood parallelized over participants with reduce_sum.
//   - Class slopes are nonnegative, so class trajectories are monotone in
//     disease time (higher = worse for every outcome).
//
// Data layout: observations sorted by participant, then outcome, then age.
// A "block" is one participant's observations of one outcome; blocks are
// contiguous, and each participant's blocks are contiguous.

functions {
  // log likelihood of one block (m observations of one outcome) under a
  // class, with the random intercept integrated out, from sufficient
  // statistics of the class-specific residuals r = Y - mean:
  //   sum_r = sum(r), sum_r2 = sum(r^2).
  real block_lpdf_cs(real sum_r, real sum_r2, int m, real sigma, real tau) {
    real s2 = square(sigma);
    real t2 = square(tau);
    real d = s2 + m * t2;
    return -0.5 * (m * log(2 * pi()) + (m - 1) * log(s2) + log(d)
                   + (sum_r2 - t2 / d * square(sum_r)) / s2);
  }

  // Class-specific log likelihood (K-vector) of every block of participant i,
  // plus its log prior class probabilities, for participants in a slice.
  real partial_sum(array[] int subj_slice, int start, int end,
                   vector Y, vector t, matrix X_obs, array[] int outcome,
                   array[] int block_start, array[] int block_end,
                   array[] int subj_block_start, array[] int subj_block_end,
                   matrix log_pi, matrix alpha, matrix beta_s, matrix beta_x,
                   vector delta, vector sigma_y, vector tau, int K) {
    real total = 0;
    for (ii in start:end) {
      int i = subj_slice[ii - start + 1];
      vector[K] lp = log_pi[i]';
      for (b in subj_block_start[i]:subj_block_end[i]) {
        int n1 = block_start[b];
        int n2 = block_end[b];
        int m = n2 - n1 + 1;
        int j = outcome[n1];
        // residual after covariates, then statistics shared by all classes
        vector[m] e = Y[n1:n2] - X_obs[n1:n2] * col(beta_x, j);
        vector[m] s = t[n1:n2] + delta[i];
        real se = sum(e);
        real se2 = dot_self(e);
        real ses = dot_product(e, s);
        real ss = sum(s);
        real ss2 = dot_self(s);
        for (k in 1:K) {
          real a = alpha[j, k];
          real bk = beta_s[j, k];
          // r = e - a - bk * s
          real sum_r = se - m * a - bk * ss;
          real sum_r2 = se2 + m * square(a) + square(bk) * ss2
                        - 2 * a * se - 2 * bk * ses + 2 * a * bk * ss;
          lp[k] += block_lpdf_cs(sum_r, sum_r2, m, sigma_y[j], tau[j]);
        }
      }
      total += log_sum_exp(lp);
    }
    return total;
  }
}

data {
  int<lower=1> N;                  // participants
  int<lower=1> J;                  // outcomes
  int<lower=1> K;                  // classes
  int<lower=1> Nobs;
  int<lower=1> Nblock;             // participant-by-outcome blocks
  int<lower=0> P;                  // observation-level covariates (no intercept)
  int<lower=1> P_pi;               // class-membership design columns (incl. intercept)

  vector[Nobs] Y;                  // severity Z-score
  vector[Nobs] t;                  // age minus reference age (years)
  array[Nobs] int<lower=1, upper=J> outcome;
  matrix[Nobs, P] X_obs;

  array[Nblock] int<lower=1, upper=Nobs> block_start;
  array[Nblock] int<lower=1, upper=Nobs> block_end;
  array[N] int<lower=1, upper=Nblock> subj_block_start;
  array[N] int<lower=1, upper=Nblock> subj_block_end;

  matrix[N, P_pi] X_pi;

  // priors centered on a converged mpjlcmm fit (prep-data.R)
  matrix[J, K] alpha_mean;
  real<lower=0> alpha_sd;
  matrix<lower=0>[J, K] beta_s_mean;
  real<lower=0> beta_s_sd;
  matrix[P, J] beta_x_mean;
  real<lower=0> beta_x_sd;
  matrix[P_pi, K > 1 ? K - 1 : 0] gamma_mean;
  real<lower=0> gamma_sd;
  real<lower=0> sigma_delta_scale;   // half-normal scale, years
  real<lower=0> sigma_y_scale;
  real<lower=0> tau_scale;

  int<lower=1> grainsize;            // reduce_sum grain size
  int<lower=0, upper=1> save_subject_gq;  // save per-participant class probabilities
}

transformed data {
  array[N] int subj_index;
  for (i in 1:N) subj_index[i] = i;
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

model {
  matrix[N, K] log_pi;
  if (K == 1) {
    log_pi = rep_matrix(0, N, 1);
  } else {
    matrix[N, K] eta = append_col(X_pi * gamma, rep_vector(0, N));
    for (i in 1:N) log_pi[i] = log_softmax(eta[i]')';
  }

  to_vector(alpha) ~ normal(to_vector(alpha_mean), alpha_sd);
  to_vector(beta_s) ~ normal(to_vector(beta_s_mean), beta_s_sd);
  to_vector(beta_x) ~ normal(to_vector(beta_x_mean), beta_x_sd);
  if (K > 1) to_vector(gamma) ~ normal(to_vector(gamma_mean), gamma_sd);
  sigma_delta ~ normal(0, sigma_delta_scale);
  delta_raw ~ std_normal();
  sigma_y ~ normal(0, sigma_y_scale);
  tau ~ normal(0, tau_scale);

  target += reduce_sum(partial_sum, subj_index, grainsize,
    Y, t, X_obs, outcome, block_start, block_end,
    subj_block_start, subj_block_end,
    log_pi, alpha, beta_s, beta_x, delta, sigma_y, tau, K);
}

generated quantities {
  // per-participant log likelihood (for LOO) and posterior class
  // probabilities; saved only if save_subject_gq == 1 (N-sized output)
  vector[save_subject_gq ? N : 0] log_lik;
  matrix[save_subject_gq ? N : 0, K] class_prob;
  if (save_subject_gq) {
    matrix[N, K] log_pi;
    if (K == 1) {
      log_pi = rep_matrix(0, N, 1);
    } else {
      matrix[N, K] eta = append_col(X_pi * gamma, rep_vector(0, N));
      for (i in 1:N) log_pi[i] = log_softmax(eta[i]')';
    }
    for (i in 1:N) {
      vector[K] lp = log_pi[i]';
      for (b in subj_block_start[i]:subj_block_end[i]) {
        int n1 = block_start[b];
        int n2 = block_end[b];
        int m = n2 - n1 + 1;
        int j = outcome[n1];
        vector[m] e = Y[n1:n2] - X_obs[n1:n2] * col(beta_x, j);
        vector[m] s = t[n1:n2] + delta[i];
        for (k in 1:K) {
          vector[m] r = e - alpha[j, k] - beta_s[j, k] * s;
          lp[k] += block_lpdf_cs(sum(r), dot_self(r), m, sigma_y[j], tau[j]);
        }
      }
      log_lik[i] = log_sum_exp(lp);
      class_prob[i] = softmax(lp)';
    }
  }
}
