# encoding: utf-8
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'

ENV['TM_SUPPORT_PATH'] ||= File.expand_path(
  '~/Library/Application Support/TextMate/Managed/Bundles/Bundle Support.tmbundle/Support/shared')
SUPPORT_AVAILABLE = File.exist?(File.join(ENV['TM_SUPPORT_PATH'], 'lib/escape.rb'))
require_relative '../environment' if SUPPORT_AVAILABLE

class GitPathTest < Minitest::Test
  def setup
    skip 'TextMate support library not found; set TM_SUPPORT_PATH' unless SUPPORT_AVAILABLE
    @saved_env = ENV.to_hash
    @temporary = File.realpath(Dir.mktmpdir('textmate-git-path-'))
    @root = File.join(@temporary, 'main checkout')
    @worktree = File.join(@temporary, 'linked worktree')
    FileUtils.mkdir_p(@root)
    git(@root, 'init', '-b', 'main')
    git(@root, 'config', 'user.name', 'Path Test')
    git(@root, 'config', 'user.email', 'path@example.invalid')
    git(@root, 'config', 'commit.gpgsign', 'false')
    git(@root, 'commit', '--allow-empty', '-m', 'Initial')
    git(@root, 'worktree', 'add', '-b', 'feature', @worktree)
    %w[TM_SELECTED_FILES TM_PROJECT_DIRECTORY TM_DIRECTORY TM_FILEPATH].each { |k| ENV.delete(k) }
  end

  def teardown
    return unless SUPPORT_AVAILABLE
    FileUtils.remove_entry(@temporary)
    ENV.replace(@saved_env)
  end

  def git(dir, *arguments)
    output, error, status = Open3.capture3('git', '-C', dir, *arguments)
    raise error unless status.success?
    output
  end

  def git_for(dir)
    ENV['TM_PROJECT_DIRECTORY'] = dir
    SCM::Git.new
  end

  def test_path_in_main_checkout
    assert_equal @root, git_for(@root).path
  end

  def test_path_in_linked_worktree
    assert_equal @worktree, git_for(@worktree).path
  end

  def test_path_from_subdirectory_of_linked_worktree
    sub = File.join(@worktree, 'a', 'b')
    FileUtils.mkdir_p(sub)
    assert_equal @worktree, git_for(sub).path
  end

  def test_add_stages_file_in_linked_worktree
    file = File.join(@worktree, 'new_file.txt')
    File.write(file, "hello\n")
    git_for(@worktree).add(file)
    assert $?.success?
    assert_equal "A  new_file.txt\n", git(@worktree, 'status', '--porcelain')
  end

  def test_current_branch_in_main_checkout_and_linked_worktree
    assert_equal 'main', git_for(@root).branch.current_name
    assert_equal 'refs/heads/feature', git_for(@worktree).branch.current_name(:long)
  end

  def test_current_branch_is_nil_when_detached
    git(@worktree, 'checkout', '--detach')
    assert_nil git_for(@worktree).branch.current_name
  end

  def test_local_config_in_linked_worktree_uses_shared_config
    git(@root, 'config', 'git-tmbundle.test', 'shared')
    config = git_for(@worktree).config
    assert_equal 'shared', config[:local, 'git-tmbundle.test']
    config[:local, 'git-tmbundle.test'] = 'changed'
    assert_equal "changed\n", git(@root, 'config', '--local', 'git-tmbundle.test')
  end

  def test_merge_message_in_linked_worktree
    assert_nil git_for(@worktree).merge_message
    git(@root, 'commit', '--allow-empty', '-m', 'Main change')
    git(@worktree, 'commit', '--allow-empty', '-m', 'Feature change')
    git(@worktree, 'merge', '--no-commit', '--no-ff', 'main')
    assert_match(/Merge branch 'main'/, git_for(@worktree).merge_message)
    assert_nil git_for(@root).merge_message
  end

  def test_list_files_applies_shared_info_exclude_in_linked_worktree
    File.write(File.join(@root, '.git', 'info', 'exclude'), "ignored.txt\n")
    File.write(File.join(@worktree, 'ignored.txt'), '')
    File.write(File.join(@worktree, 'kept.txt'), '')
    assert_equal ['kept.txt'], git_for(@worktree).list_files(@worktree, :type => 'o')
  end
end
