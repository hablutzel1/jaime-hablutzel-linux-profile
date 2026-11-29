# Installation #

Start downloading repo with:

```
git clone https://github.com/hablutzel1/jaime-hablutzel-linux-profile.git ~/.jaime-hablutzel-linux-profile
```

Now, to configure the profile for Bash (the default) or zsh, run it from any shell:

```
~/.jaime-hablutzel-linux-profile/configure-profile [--non-interactive] [--minimal] [bash|zsh]
```

The chosen shell is remembered in `~/.jhlp_shell` for the automatic runs after every pull. Open a new terminal to load the changes.

## Options ##

* `bash` | `zsh` — the shell to configure. Defaults to `bash`, or to the shell remembered in `~/.jhlp_shell` from a previous run.
* `--minimal` — configure only my home directory, for shared or multi-user hosts: no `sudo`, no package installs, no changes to system files (`/etc/rsyslog.d`, `/etc/profile`), it never touches `~/.ssh/authorized_keys`, and it adds no auto-update cron (instead, each interactive shell pulls in the background at most once an hour, and `jh_update_profile` pulls at once; either re-runs this script through the `post-merge` hook). `~/.bash_profile` sources `~/.profile` (keeping the distro's own `~/.profile`) instead of `~/.bashrc` directly. Remembered in `~/.jhlp_minimal`, so the automatic runs after every pull stay minimal.
* `--non-interactive` — skip anything that needs a prompt or a TTY (package installs, the tmux install question). The `post-merge` hook uses this for the runs after every pull.

# Where a command goes #

* `lib/*.bash` plus a `bin/<name>` symlink to `bin/jhlp-run`: every command that does not need to change the shell it is typed in. Written once in bash (3.2 compatible), it runs the same from bash, zsh, scripts, `sudo` and non-interactive SSH. This includes what would otherwise be an alias taking arguments.
* `jhlp_aliases` (POSIX sh, sourced by bash and zsh): aliases, and functions that must change the current shell (`cd`, variables, history).
* `jhlp_bashrc`: the same, when it needs bash, e.g. `jh_super`.
* `jhlp_init`: code that runs at every shell startup, not on demand.

# TODOS #

* Evaluate to make this repository private (but does it really dangerously provide information about my environment?) while keeping it comfortable to use it from any place, even from third party infrastructure, maybe by generating quick read-only access keys for every server that it will be deployed to?. Another option for beginning would be just removing it from any public listing, if GitHub allows for this. Maybe it would be a good idea to publish it in a Blobfish's managed Git server, otherwise too much trust in being put in GitHub.
* Explore other alternatives to share these files (and keep them updated) across Linux servers, e.g. Ansible (maybe with a user local installation), Puppet, Chef, etc. If possible try to migrate to one of these standard tools as they could make it easier to update configuration. Evaluate to use something different than Ansible as this one is already being used for https://bitbucket.org/blobfisheirl/blobfish-ansible-automation/. But consider that requiring Ansible to be installed in each of the nodes could increment too much the dependencies required to run this project, so maybe the best bet is to just keep it as simple as possible, e.g. even preferring to use sh instead of bash.
* Evaluate to use this to increment/replicate the list of my known SSH hosts, e.g. Bitbucket or GitHub. Do not forget to explore SSHFP too. Maybe this script could install its own copy of .ssh/known_hosts and we could additionally provide a companion script to help update the bundled known_hosts from the known_hosts of the current system (ignoring duplicates). Anyway, look for a more standard solution for this as it has to be a very common productivity affecting problem. Evaluate possible integration with my Termius list of known hosts.
* Evaluate to sign (with a key being held in hardware) every commit made to this repository and configure the automated `git pull` in each server to only accept incoming commits if they are signed with a previously authorized key.
* Add the origin_ssh remote automatically as I need it from time to time.
* Support the configuration required to send emails directly from the terminal, e.g. with mailx.
* Evaluate to put my home folder under version control with etckeeper, with everything but Bash related configuration files excluded by default (see https://serverfault.com/questions/411494/etckeeper-on-custom-directory/411512#comment812342_411512).
* Explore if GitHub imposes a quota on the number of fetches on a repository (from the same or different locations) because it was observed in one in the past that there were apparently a lot of cron/git/git-remote-http processes opened/frozen at a given time and that triggered the OOM killer.
* Configure my .forward defaulting to my personal email, but allowing it to be overridden.
* Apparently this type of personal configuration projects are called Dotfiles (https://github.com/ajmalsiddiqui/dotfiles, https://www.freecodecamp.org/news/dive-into-dotfiles-part-1-e4eb1003cff6/, https://github.com/pawelgrzybek/dotfiles/tree/master). TODO research more on this practice and into the standard tooling that they use.
* Confirm if we are following the guidelines of the TLCL book, "Modifying the Environment", "Which Files Should We Modify?".
* Check if it would be possible to merge all Bash history files in some chosen hosts (e.g. the trusted workstations). Maybe by retrieving the Bash history on SSH connection/disconnection and merge it to the client's Bash history.

