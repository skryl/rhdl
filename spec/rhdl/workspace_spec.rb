# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'open3'
require 'tmpdir'

RSpec.describe 'CIRCT project boundaries' do
  let(:projects) do
    { 'circt-host' => { 'kind' => 'cpp', 'requires' => [] },
      'circt-sdk' => { 'kind' => 'gems', 'requires' => ['circt-host'] },
      'circt-app' => { 'kind' => 'bun', 'requires' => ['circt-sdk'] },
      'circt-workspace' => { 'kind' => 'integration', 'requires' => [] } }
  end
  let(:workspace) { File.join(@root, 'packages/circt-workspace') }
  let(:host) { File.join(@root, 'packages/circt-host') }
  let(:sdk) { File.join(@root, 'packages/circt-sdk') }

  around do |example|
    GitFixture.mktmpdir('project boundaries ') do |dir|
      @root = File.join(dir, 'checkout')
      example.run
    end
  end

  def git(dir, *args)
    out, status = Open3.capture2e('git', '-c', 'user.name=Test', '-c', 'user.email=test@example.org',
                                '-c', 'commit.gpgsign=false', *args, chdir: dir)
    raise out unless status.success?

    out.strip
  end

  def commit(dir)
    git(dir, 'add', '-A')
    git(dir, 'commit', '-qm', 'fixture')
  end

  def fixture(pinned: [])
    FileUtils.mkdir_p(workspace)
    git(@root, 'init', '-q')
    File.write(File.join(workspace, 'projects.json'), JSON.generate('schema' => 1, 'projects' => projects))
    FileUtils.cp(Dir[File.expand_path('../../packages/circt-workspace/*.rb', __dir__)], workspace)
    (projects.keys - ['circt-workspace']).each do |name|
      dir = File.join(@root, 'packages', name)
      FileUtils.mkdir_p(File.join(dir, '.github/workflows'))
      File.write(File.join(dir, 'LICENSE'), "MIT\n")
      File.write(File.join(dir, 'README.md'), "# #{name}\n")
      File.write(File.join(dir, '.github/workflows/ci.yml'), "jobs:\n  test:\n    steps: []\n")
      File.symlink('../circt-host', File.join(dir, 'native')) if name == 'circt-sdk'
      next unless pinned.include?(name)

      git(dir, 'init', '-q')
      commit(dir)
      git(@root, 'config', '-f', '.gitmodules', "submodule.packages/#{name}.path", "packages/#{name}")
      git(@root, 'config', '-f', '.gitmodules', "submodule.packages/#{name}.url", "https://github.com/circtio/#{name}.git")
    end
    commit(@root)
  end

  def run_script(*args, error: nil)
    env = { 'RUBYOPT' => nil, 'RUBYLIB' => nil, 'BUNDLE_GEMFILE' => nil, 'GIT_ALLOW_PROTOCOL' => 'file' }
    result, status = Open3.capture2e(env, RbConfig.ruby, '--disable-gems', File.join(workspace, 'verify.rb'),
                                    *args, chdir: File.dirname(@root))
    expect(status.success?).to eq(error.nil?), result
    expect(result).to match(error) if error
    result
  end

  it 'isolates inherited Git paths and hooks and restores them after a fixture' do
    inherited = {
      'GIT_DIR' => @root, 'GIT_WORK_TREE' => @root, 'GIT_INDEX_FILE' => File.join(@root, 'foreign-index'),
      'GIT_CONFIG_COUNT' => '1', 'GIT_CONFIG_KEY_0' => 'core.hooksPath', 'GIT_CONFIG_VALUE_0' => @root,
      'GIT_ALLOW_PROTOCOL' => 'https'
    }
    ENV.update(inherited)
    GitFixture.mktmpdir('nested fixture ') do |dir|
      expect(ENV.values_at('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE')).to eq([nil, nil, nil])
      expect(git(dir, 'config', '--get', 'core.hooksPath')).to eq(File::NULL)
      expect(ENV['GIT_ALLOW_PROTOCOL']).to eq('file')
    end
    expect(ENV.to_h.slice(*inherited.keys)).to eq(inherited)
  end

  it 'exports only committed files and the transitive dependencies of the selected project' do
    fixture
    File.write(File.join(host, 'local-only'), 'ignored')
    dest = File.join(File.dirname(@root), 'isolated dependencies')
    run_script('--snapshot', 'circt-sdk', dest)
    expect(Dir.children(dest)).to contain_exactly('circt-host', 'circt-sdk')
    expect(File.read(File.join(dest, 'circt-sdk/native/README.md'))).to eq("# circt-host\n")
    expect(File).not_to exist(File.join(dest, 'circt-host/local-only'))
    run_script('--snapshot', 'circt-app', dest, error: /exist/i)
    expect(Dir.children(dest)).to contain_exactly('circt-host', 'circt-sdk')
    run_script('--snapshot', 'circt-app', "#{dest}2")
    expect(Dir.children("#{dest}2")).to contain_exactly('circt-host', 'circt-sdk', 'circt-app')
  end

  it 'never fetches missing objects from a partial clone or leaves a partial snapshot' do
    fixture
    git(@root, 'config', 'uploadpack.allowfilter', 'true')
    parent = File.dirname(@root)
    source = File.join(parent, 'source')
    FileUtils.mv(@root, source)
    git(parent, 'clone', '--filter=blob:none', '--no-checkout', "file://#{source}", @root)
    # Give the checkout its metadata and files, but leave payloads out of
    # the object store. A normal Git archive would fetch them on demand.
    git(@root, 'read-tree', 'HEAD')
    FileUtils.cp_r(File.join(source, 'packages'), @root)
    git(@root, 'checkout', 'HEAD', '--', 'packages/circt-workspace', 'packages/circt-sdk/native',
        'packages/circt-sdk/.github', 'packages/circt-host/.github', 'packages/circt-app/.github')
    dest = File.join(parent, 'export')
    ENV['GIT_TRACE'] = File.join(parent, 'git.trace')
    run_script('--snapshot', 'circt-sdk', dest, error: /Cannot extract|promisor|lazy fetch/i)
    expect(File.read(ENV.fetch('GIT_TRACE'))).not_to include('git-upload-pack')
    expect(File).not_to exist(dest)
  end

  it 'never combines local dependency metadata with committed snapshot sources' do
    fixture
    dest = File.join(File.dirname(@root), 'dirty')
    projects['circt-app']['requires'] = []
    File.write(File.join(workspace, 'projects.json'), JSON.generate('schema' => 1, 'projects' => projects))
    run_script('--snapshot', 'circt-app', dest, error: /uncommitted.*projects\.json/)
    expect(File).not_to exist(dest)
    git(@root, 'restore', 'packages/circt-workspace/projects.json')

    File.unlink(File.join(sdk, 'native'))
    File.symlink('../circt-host/README.md', File.join(sdk, 'native'))
    git(@root, 'add', 'packages/circt-sdk/native')
    run_script('--snapshot', 'circt-app', dest, error: /uncommitted.*native/)
    expect(File).not_to exist(dest)
  end

  it 'detects a modified workflow in a pinned project before creating a snapshot' do
    fixture(pinned: %w[circt-host circt-sdk circt-app])
    dest = File.join(File.dirname(@root), 'dirty')
    File.write(File.join(host, '.github/workflows/ci.yml'), "jobs: {}\n")
    run_script('--snapshot', 'circt-app', dest, error: /uncommitted.*ci\.yml/)
    expect(File).not_to exist(dest)
  end

  it 'rejects cycles before any files are written' do
    projects['circt-host']['requires'] = ['circt-app']
    fixture
    run_script(error: /cyclic|cycle/i)
  end

  it 'reports a missing dependency or a link outside its project' do
    projects['circt-sdk']['requires'] = []
    fixture
    run_script(error: /circt-sdk.*circt-host/)
    File.unlink(File.join(sdk, 'native'))
    File.symlink('../..', File.join(sdk, 'native'))
    commit(@root)
    run_script(error: /native.*outside/)
  end

  it 'catches a committed symlink that only works because of an untracked build file' do
    fixture
    File.symlink('../circt-host/generated', File.join(sdk, 'helper'))
    commit(@root)
    File.write(File.join(host, 'generated'), 'only here')
    run_script(error: /helper.*untracked/)
  end

  it 'rejects an untracked intermediate alias to a committed file' do
    fixture
    File.symlink('../circt-host/local-build', File.join(sdk, 'helper'))
    commit(@root)
    File.symlink('README.md', File.join(host, 'local-build'))
    run_script(error: /helper.*untracked/)
  end

  it 'rejects a link that exits the packages root even if it comes back into the checkout' do
    fixture
    File.symlink('../../packages/circt-host/README.md', File.join(sdk, 'helper'))
    commit(@root)
    run_script(error: /helper.*outside/)
  end

  it 'rejects missing and self dependencies' do
    projects['circt-app']['requires'] = %w[circt-missing circt-app]
    fixture
    run_script(error: /circt-app.*invalid dependencies.*circt-missing.*circt-app/)
  end

  it 'keeps optional compatibility links out of the build graph' do
    projects['circt-sdk']['optional'] = ['circt-app']
    fixture
    File.symlink('../circt-app', File.join(sdk, 'desktop'))
    commit(@root)
    dest = File.join(File.dirname(@root), 'minimal')
    run_script('--snapshot', 'circt-sdk', dest)
    expect(Dir.children(dest)).to contain_exactly('circt-host', 'circt-sdk')
  end

  it 'requires the standalone workflow and checks its sibling checkouts' do
    fixture
    ci = File.join(host, '.github/workflows/ci.yml')
    File.write(ci, <<~YAML)
      jobs:
        test:
          steps:
            - uses: actions/checkout@v4
              with:
                repository: circtio/circt-app
    YAML
    commit(@root)
    run_script(error: /circt-host.*circt-app/)
    File.delete(ci)
    commit(@root)
    run_script(error: /circt-host.*workflow/)
  end

  it 'rejects a project removed from Git even if the local checkout still has its files' do
    fixture
    git(@root, 'rm', '-rq', '--cached', 'packages/circt-host')
    git(@root, 'commit', '-qm', 'forget host')
    run_script(error: /circt-host.*tracked/)
  end

  it 'rejects a partial conversion to submodules' do
    fixture(pinned: ['circt-host'])
    run_script(error: /gitlinks/)
  end

  it 'checks actual child commits, submodule URLs and missing checkouts without network access' do
    fixture(pinned: %w[circt-host circt-sdk circt-app])
    run_script
    dest = File.join(File.dirname(@root), 'split')
    run_script('--snapshot', 'circt-sdk', dest)
    expect(File.read(File.join(dest, 'circt-sdk/native/README.md'))).to eq("# circt-host\n")
    git(@root, 'config', '-f', '.gitmodules', 'submodule.packages/circt-host.url', 'https://example.org/other')
    run_script(error: /circt-host.*URL/)
    git(@root, 'restore', '.gitmodules')
    File.write(File.join(host, 'changed'), 'changed')
    commit(host)
    run_script(error: /circt-host.*expected/)
    FileUtils.mv(host, File.join(File.dirname(@root), 'uninitialized'))
    FileUtils.mkdir_p(host)
    run_script(error: /circt-host.*not initialized/)
  end
end
