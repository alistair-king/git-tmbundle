# encoding: utf-8
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'
require_relative '../worktrees'

class GitWorktreesTest < Minitest::Test
  def setup
    @temporary = File.realpath(Dir.mktmpdir('textmate-worktrees-'))
    @root = File.join(@temporary, 'main checkout')
    FileUtils.mkdir_p(@root)
    git('init', '-b', 'main')
    git('config', 'user.name', 'Worktree Test')
    git('config', 'user.email', 'worktree@example.invalid')
    git('config', 'commit.gpgsign', 'false')
    File.write(File.join(@root, 'file.txt'), "original\n")
    git('add', '.')
    git('commit', '-m', 'Initial')
    @repository = GitWorktrees::Repository.new(@root, 'git')
  end

  def teardown
    FileUtils.remove_entry(@temporary)
  end

  def git(*arguments)
    output, error, status = Open3.capture3('git', '-C', @root, *arguments)
    raise error unless status.success?
    output
  end

  def test_discovers_main_and_linked_worktrees_from_either_checkout
    destination = File.join(@temporary, "linked space é\ncheckout")
    @repository.create(destination, :new, 'feature/task')
    linked = GitWorktrees::Repository.new(destination, 'git')
    assert_equal @repository.list, linked.list
    assert_equal destination, linked.root
    assert_equal 'refs/heads/feature/task', linked.list.last['branch']
  end

  def test_creates_new_branch_without_switching_current_checkout
    destination = @repository.create('new checkout', :new, 'feature/new')
    assert_equal File.join(@temporary, 'new checkout'), destination
    assert_equal 'main', git('branch', '--show-current').strip
    assert File.file?(File.join(destination, 'file.txt'))
  end

  def test_creates_existing_branch_and_excludes_occupied_branches
    git('branch', 'available')
    assert_equal ['available'], @repository.branches
    @repository.create(File.join(@temporary, 'existing'), :existing, 'available')
    assert_empty @repository.branches
    assert_raises(GitWorktrees::Error) { @repository.create(File.join(@temporary, 'other'), :existing, 'available') }
  end

  def add_origin_with_branch(branch)
    origin = File.join(@temporary, 'origin.git')
    git('init', '--bare', origin)
    git('remote', 'add', 'origin', origin)
    git('push', 'origin', "HEAD:refs/heads/#{branch}")
    origin
  end

  def test_creates_remote_branch_with_tracking
    add_origin_with_branch('feature/remote')
    destination = @repository.create('remote checkout', :remote, 'feature/remote')
    linked = GitWorktrees::Repository.new(destination, 'git')
    assert_equal 'feature/remote', linked.run('branch', '--show-current').strip
    assert_equal 'origin/feature/remote', linked.run('rev-parse', '--abbrev-ref', '@{upstream}').strip
    assert_equal 'main', git('branch', '--show-current').strip
  end

  def test_fetches_branch_pushed_after_clone
    origin = add_origin_with_branch('placeholder')
    git('push', origin, 'HEAD:refs/heads/late')
    refute_includes git('branch', '-r'), 'origin/late'
    @repository.create('late checkout', :remote, 'late')
    assert_includes git('branch', '-r'), 'origin/late'
  end

  def test_remote_branch_in_single_branch_clone
    origin = add_origin_with_branch('topic')
    git('push', 'origin', 'HEAD:refs/heads/main')
    clone = File.join(@temporary, 'single clone')
    _, error, status = Open3.capture3('git', 'clone', '--single-branch', '--branch', 'main', origin, clone)
    raise error unless status.success?
    repository = GitWorktrees::Repository.new(clone, 'git')
    destination = repository.create('single topic', :remote, 'topic')
    linked = GitWorktrees::Repository.new(destination, 'git')
    assert_equal 'origin/topic', linked.run('rev-parse', '--abbrev-ref', '@{upstream}').strip
    mappings = repository.run('config', '--get-all', 'remote.origin.fetch').lines.map(&:chomp)
    assert_equal ['+refs/heads/main:refs/remotes/origin/main', '+refs/heads/topic:refs/remotes/origin/topic'], mappings
  end

  def test_remote_branch_without_fetch_configuration
    add_origin_with_branch('unmapped')
    git('config', '--unset-all', 'remote.origin.fetch')
    destination = @repository.create('unmapped checkout', :remote, 'unmapped')
    linked = GitWorktrees::Repository.new(destination, 'git')
    assert_equal 'origin/unmapped', linked.run('rev-parse', '--abbrev-ref', '@{upstream}').strip
  end

  def test_remote_branch_excluded_by_negative_refspec
    add_origin_with_branch('team/topic')
    git('config', '--add', 'remote.origin.fetch', '^refs/heads/team/*')
    error = assert_raises(GitWorktrees::Error) { @repository.create('excluded checkout', :remote, 'team/topic') }
    assert_includes error.message, 'excludes team/topic'
    refute File.exist?(File.join(@temporary, 'excluded checkout'))
    assert_equal 1, @repository.list.size
  end

  def test_remote_branch_with_colliding_tag
    add_origin_with_branch('topic')
    git('tag', 'origin/topic')
    @repository.create('tag collision', :remote, 'topic')
    assert_equal 'origin', git('config', 'branch.topic.remote').strip
    assert_equal 'refs/heads/topic', git('config', 'branch.topic.merge').strip
    assert_equal 'refs/remotes/origin/topic', git('rev-parse', '--symbolic-full-name', 'topic@{upstream}').strip
  end

  def test_remote_branch_keeps_default_fetch_mapping
    add_origin_with_branch('wide')
    @repository.create('wide checkout', :remote, 'wide')
    assert_equal ['+refs/heads/*:refs/remotes/origin/*'], git('config', '--get-all', 'remote.origin.fetch').lines.map(&:chomp)
  end

  def test_remote_branch_refuses_existing_local_branch
    add_origin_with_branch('taken')
    git('branch', 'taken')
    error = assert_raises(GitWorktrees::Error) { @repository.create('taken checkout', :remote, 'taken') }
    assert_includes error.message, 'already exists'
    refute File.exist?(File.join(@temporary, 'taken checkout'))
  end

  def test_missing_or_invalid_remote_branch
    add_origin_with_branch('present')
    assert_raises(GitWorktrees::Error) { @repository.create('missing checkout', :remote, 'absent') }
    assert_equal ['+refs/heads/*:refs/remotes/origin/*'], git('config', '--get-all', 'remote.origin.fetch').lines.map(&:chomp)
    assert_raises(GitWorktrees::Error) { @repository.create('dash checkout', :remote, '--upload-pack=touch SHOULD_NOT_EXIST') }
    assert_raises(GitWorktrees::Error) { @repository.create('bad checkout', :remote, 'bad..name') }
    refute File.exist?(File.join(@root, 'SHOULD_NOT_EXIST'))
    assert_equal 1, @repository.list.size
  end

  def test_create_command_prompts_for_remote_branch
    add_origin_with_branch('prompted')
    prompts, opened = run_create_command(['prompted', File.join(@temporary, 'prompted checkout')])
    assert_match(/Branch name/, prompts.first[:prompt])
    assert_equal File.join(@temporary, 'main checkout-prompted'), prompts.last[:default]
    assert_equal [File.join(@temporary, 'prompted checkout')], opened
    assert_equal 'refs/heads/prompted', @repository.list.last['branch']
  end

  def run_create_command(answers)
    prompts, opened = [], []
    ui = Object.new
    ui.define_singleton_method(:request_string) { |options| prompts << options; answers.shift }
    commands = GitWorktrees::Commands.new(@repository, ui)
    commands.define_singleton_method(:open_path) { |path| opened << path }
    commands.create
    [prompts, opened]
  end

  def test_create_command_opens_existing_worktree_for_branch
    path = @repository.create('already here', :new, 'busy')
    prompts, opened = run_create_command(['busy'])
    assert_equal [path], opened
    assert_equal 1, prompts.size
    assert_equal 2, @repository.list.size
  end

  def test_create_command_opens_main_checkout_for_its_branch
    _, opened = run_create_command(['main'])
    assert_equal [@root], opened
    assert_equal 1, @repository.list.size
  end

  def test_create_command_uses_existing_local_branch_without_fetching
    git('branch', 'local-only')
    destination = File.join(@temporary, 'local only checkout')
    _, opened = run_create_command(['local-only', destination])
    assert_equal [destination], opened
    assert_equal 'refs/heads/local-only', @repository.list.last['branch']
  end

  def test_detached_revision_and_invalid_revision
    @repository.create(File.join(@temporary, 'detached'), :detached, 'HEAD')
    assert @repository.list.last['detached']
    assert_raises(GitWorktrees::Error) { @repository.create(File.join(@temporary, 'invalid'), :detached, 'no-such-revision') }
  end

  def test_refuses_existing_destination_and_option_like_branch
    assert_raises(GitWorktrees::Error) { @repository.create(@root, :new, 'feature') }
    assert_raises(GitWorktrees::Error) { @repository.create(File.join(@temporary, 'bad'), :new, '--force') }
  end

  def test_dirty_and_untracked_worktrees_cannot_be_removed
    path = @repository.create('dirty', :new, 'dirty')
    File.write(File.join(path, 'file.txt'), "modified\n")
    assert_raises(GitWorktrees::Error) { @repository.remove(path) }
    File.write(File.join(path, 'file.txt'), "original\n")
    File.write(File.join(path, 'untracked'), 'keep me')
    assert_raises(GitWorktrees::Error) { @repository.remove(path) }
    assert File.directory?(path)
  end

  def test_clean_removal_keeps_branch
    path = @repository.create('clean', :new, 'keep-branch')
    @repository.remove(path)
    refute File.exist?(path)
    assert_includes @repository.branches, 'keep-branch'
  end

  def test_main_current_and_locked_worktrees_are_protected
    path = @repository.create('locked', :new, 'locked')
    git('worktree', 'lock', '--reason', 'Keep this checkout', path)
    assert_empty @repository.removable
    assert_raises(GitWorktrees::Error) { @repository.remove(path) }
    assert_raises(GitWorktrees::Error) { @repository.remove(path, force: true) }
    assert_raises(GitWorktrees::Error) { @repository.remove(@root) }
    assert_raises(GitWorktrees::Error) { @repository.remove(@root, force: true) }
    git('worktree', 'unlock', path)
    linked = GitWorktrees::Repository.new(path, 'git')
    assert_empty linked.removable
    assert_raises(GitWorktrees::Error) { linked.remove(path) }
    assert_raises(GitWorktrees::Error) { linked.remove(path, force: true) }
  end

  def test_inherited_git_overrides_do_not_redirect_commands
    previous = ENV.to_h.select { |key, _| key.start_with?('GIT_') }
    ENV['GIT_DIR'] = File.join(@temporary, 'nonexistent')
    ENV['GIT_WORK_TREE'] = @temporary
    ENV['GIT_INDEX_FILE'] = File.join(@temporary, 'wrong-index')
    assert_equal @root, GitWorktrees::Repository.new(@root, 'git').root
    @repository.create('isolated', :new, 'isolated')
    refute File.exist?(ENV['GIT_INDEX_FILE'])
  ensure
    ENV.keys.grep(/\AGIT_/).each { |key| ENV.delete(key) }
    previous.each { |key, value| ENV[key] = value }
  end

  def test_parser_preserves_spaces_newlines_and_lock_reasons
    output = "worktree /tmp/main\0HEAD abc\0branch refs/heads/main\0\0worktree /tmp/a\nb c\0HEAD def\0detached\0locked reason with spaces\0\0"
    entries = GitWorktrees::Repository.parse_list(output)
    assert_equal 2, entries.size
    assert_equal "/tmp/a\nb c", entries.last['worktree']
    assert_equal 'reason with spaces', entries.last['locked']
  end

  class CancelUI
    def menu(_items); nil; end
    def request_string(_options); nil; end
  end

  def test_list_reports_checkouts_and_escapes_html
    path = @repository.create('checkout <script> & space', :new, 'feature/<review>')
    output, = capture_io { GitWorktrees::Commands.new(@repository, CancelUI.new).list }
    assert_includes output, 'Main; Current'
    assert_includes output, 'feature/&lt;review&gt;'
    assert_includes output, CGI.escapeHTML(path)
    refute_includes output, '<script>'
    assert_includes output, git('rev-parse', 'HEAD').strip
    assert_equal 2, @repository.list.size
    assert_equal 'main', git('branch', '--show-current').strip
  end

  def test_list_includes_detached_locked_and_missing_worktrees
    path = @repository.create('locked report', :detached, 'HEAD')
    git('worktree', 'lock', '--reason', 'Keep <this>', path)
    missing = @repository.create('missing report', :new, 'missing-report')
    FileUtils.remove_entry(missing)
    output, = capture_io { GitWorktrees::Commands.new(@repository, CancelUI.new).list }
    assert_includes output, 'Detached HEAD'
    assert_includes output, 'Locked: Keep &lt;this&gt;'
    assert_includes output, 'Missing / prunable'
    assert_includes output, missing
  end

  def test_cancelling_open_and_create_does_nothing
    commands = GitWorktrees::Commands.new(@repository, CancelUI.new)
    commands.open
    commands.create
    assert_equal 1, @repository.list.size
  end

  def test_cancelling_remove_keeps_checkout
    path = @repository.create('cancel removal', :new, 'cancel-removal')
    ui = Object.new
    ui.define_singleton_method(:menu) { |_items| 0 }
    ui.define_singleton_method(:alert) { |*_arguments| 'Cancel' }
    GitWorktrees::Commands.new(@repository, ui).remove
    assert File.directory?(path)
    assert_equal 2, @repository.list.size
  end

  def test_force_remove_discards_local_changes_and_keeps_branch
    path = @repository.create('force removal', :new, 'force-removal')
    File.write(File.join(path, 'file.txt'), "modified\n")
    File.write(File.join(path, 'untracked'), 'discard me')
    ui = Object.new
    ui.define_singleton_method(:menu) { |_items| 0 }
    ui.define_singleton_method(:alert) { |_style, _title, _prompt, *buttons| buttons.last }
    capture_io { GitWorktrees::Commands.new(@repository, ui).remove }
    refute File.exist?(path)
    assert_equal 1, @repository.list.size
    assert_includes @repository.branches, 'force-removal'
  end

  def test_paths_and_revisions_are_passed_as_arguments
    path = File.join(@temporary, 'checkout; $(touch SHOULD_NOT_EXIST)')
    @repository.create(path, :new, 'literal-path')
    assert File.file?(File.join(path, 'file.txt'))
    refute File.exist?(File.join(@root, 'SHOULD_NOT_EXIST'))
    assert_raises(GitWorktrees::Error) do
      @repository.create('bad revision', :detached, 'HEAD; touch SHOULD_NOT_EXIST')
    end
    refute File.exist?(File.join(@root, 'SHOULD_NOT_EXIST'))
  end

  def test_open_does_not_inherit_originating_project_uuid
    destination = @repository.create('open target', :new, 'open-target')
    commands = GitWorktrees::Commands.new(@repository, CancelUI.new)
    calls = []
    commands.define_singleton_method(:system) { |*args| calls << args; true }
    previous = ENV['TM_MATE']
    ENV['TM_MATE'] = '/path with spaces/mate'
    capture_io { commands.open_path(destination) }
    assert_equal [{ 'TM_PROJECT_UUID' => nil }, '/path with spaces/mate', '--async', '--', destination], calls.fetch(0)
  ensure
    ENV['TM_MATE'] = previous
  end
end
