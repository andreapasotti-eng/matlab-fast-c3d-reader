function test_c3d_readers()
%TEST_C3D_READERS Automated verification suite for all three C3D readers.
%   Generates temporary synthetic C3D files in TEMPDIR (Float, Int16 with occluded
%   markers, Markers-only, Analog-only, and a ~10 MB benchmark file), runs all
%   readers against known ground truth, asserts numerical equivalence, and cleans up.

    thisDir = fileparts(mfilename('fullpath'));
    repoRoot = fileparts(thisDir);
    addpath(fullfile(repoRoot, 'src'));
    addpath(thisDir);

    randn('seed', 42); %#ok<RAND>
    fprintf('Running C3D Reader Test Suite...\n');

    %% Test 1: Float Format (Markers + Analog)
    f1 = [tempname '.c3d'];
    c1 = onCleanup(@() safeDelete(f1)); %#ok<NASGU>

    nFrames = 200; nMarkers = 12; nAnalog = 8; apf = 10;
    t = linspace(0, 2, nFrames)';
    markersGT = zeros(nFrames, nMarkers, 3);
    for m = 1:nMarkers
        markersGT(:, m, 1) = 100 * sin(2 * pi * 0.8 * t + m * 0.3);
        markersGT(:, m, 2) = 50 * cos(2 * pi * 0.5 * t + m * 0.2);
        markersGT(:, m, 3) = 800 + 40 * sin(2 * pi * 1.2 * t + m * 0.1);
    end
    tA = linspace(0, 2, nFrames * apf)';
    analogGT = zeros(nFrames * apf, nAnalog);
    for ch = 1:nAnalog
        analogGT(:, ch) = 150 * sin(2 * pi * (2 + ch) * tA);
    end
    camGT = uint8(repmat(21, nFrames, nMarkers));
    resGT = repmat(0.4, nFrames, nMarkers);

    opts1 = struct('frameRate', 100, 'analogPerFrame', apf, 'scale', -0.2, ...
                   'cameraInfo', camGT, 'residualError', resGT);
    write_synthetic_c3d(f1, markersGT, analogGT, opts1);

    readers = {@c3d_read_ultra_optimized_fixed, @c3d_read_safe_fast, @c3d_read_2gb_optimized};
    names = {'ultra_optimized_fixed', 'safe_fast', '2gb_optimized'};

    for k = 1:numel(readers)
        d = readers{k}(f1, false);
        assert(d.nMarkers == nMarkers && d.nAnalogChannels == nAnalog);
        assert(abs(d.frameRate - 100) < 1e-5 && abs(d.analogFrameRate - 1000) < 1e-4);
        assert(max(abs(d.markers(:) - single(markersGT(:)))) < 1e-4);
        assert(max(abs(d.analog(:) - single(analogGT(:)))) < 1e-4);
        assert(isequal(d.cameraInfo, camGT));
        assert(max(abs(d.residualError(:) - single(resGT(:)))) < 1e-3);
        fprintf('  [PASS] Test 1 (Float Markers+Analog) -> %s\n', names{k});
    end

    %% Test 2: Int16 Format (Scale > 0, Missing Marker + Zero-Axis Crossing)
    f2 = [tempname '.c3d'];
    c2 = onCleanup(@() safeDelete(f2)); %#ok<NASGU>

    markersInt = markersGT;
    markersInt(1:end, 1, 1) = 0; % valid zero crossing on X only -> must NOT become NaN
    markersInt(50:60, 3, :) = NaN; % truly occluded marker -> must become NaN
    analogInt = round(analogGT);

    opts2 = struct('frameRate', 120, 'analogPerFrame', 5, 'scale', 0.1, ...
                   'cameraInfo', camGT, 'residualError', repmat(0.3, nFrames, nMarkers));
    analogIntSub = analogInt(1:(nFrames * 5), :);
    write_synthetic_c3d(f2, markersInt, analogIntSub, opts2);

    for k = 1:numel(readers)
        d = readers{k}(f2, false);
        assert(all(all(isnan(squeeze(d.markers(50:60, 3, :))))), 'Occluded marker should be NaN');
        assert(all(~isnan(d.markers(:, 1, 1))), 'Zero on single axis should remain valid');
        validMask = ~isnan(markersInt);
        maxErr = max(abs(double(d.markers(validMask)) - markersInt(validMask)));
        assert(maxErr <= 0.11, 'Int16 marker quantization error exceeded');
        assert(max(abs(double(d.analog(:)) - analogIntSub(:))) == 0);
        assert(isequal(d.cameraInfo(1:40, :), camGT(1:40, :)));
        fprintf('  [PASS] Test 2 (Int16 + Occluded Marker) -> %s (max err %.4f mm)\n', names{k}, maxErr);
    end

    %% Test 3: Markers-Only
    f3 = [tempname '.c3d'];
    c3 = onCleanup(@() safeDelete(f3)); %#ok<NASGU>
    write_synthetic_c3d(f3, markersGT, [], struct('frameRate', 100, 'scale', -0.1));
    for k = 1:numel(readers)
        d = readers{k}(f3, false);
        assert(isempty(d.analog) && d.nAnalogChannels == 0);
        assert(max(abs(d.markers(:) - single(markersGT(:)))) < 1e-4);
        fprintf('  [PASS] Test 3 (Markers-Only) -> %s\n', names{k});
    end

    %% Test 4: Analog-Only
    f4 = [tempname '.c3d'];
    c4 = onCleanup(@() safeDelete(f4)); %#ok<NASGU>
    write_synthetic_c3d(f4, [], analogGT, struct('frameRate', 100, 'analogPerFrame', apf, 'scale', -0.1));
    for k = 1:3
        d = readers{k}(f4, false);
        assert(isempty(d.markers) && d.nMarkers == 0);
        assert(max(abs(d.analog(:) - single(analogGT(:)))) < 1e-4);
        fprintf('  [PASS] Test 4 (Analog-Only) -> %s\n', names{k});
    end

    %% Test 5: Throughput Benchmark (~10.5 MB Float C3D)
    f5 = [tempname '.c3d'];
    c5 = onCleanup(@() safeDelete(f5)); %#ok<NASGU>
    bFrames = 3000; bMarkers = 40; bAnalog = 16; bApf = 10;
    bMarkersGT = randn(bFrames, bMarkers, 3, 'single') * 500;
    bAnalogGT = randn(bFrames * bApf, bAnalog, 'single') * 100;
    write_synthetic_c3d(f5, bMarkersGT, bAnalogGT, struct('frameRate', 100, 'analogPerFrame', bApf, 'scale', -0.1));
    fileInfo = dir(f5);
    sizeMB = fileInfo.bytes / (1024^2);

    fprintf('\nBenchmark (%.2f MB synthetic Float C3D: %d frames x %d markers + %d analog @ 1kHz):\n', ...
        sizeMB, bFrames, bMarkers, bAnalog);
    for k = 1:numel(readers)
        tStart = tic;
        d = readers{k}(f5, false);
        elapsed = toc(tStart);
        assert(size(d.markers, 1) == bFrames);
        fprintf('  %-24s : %6.2f ms (%7.2f MB/s)\n', names{k}, elapsed * 1000, sizeMB / elapsed);
    end
    fprintf('ALL C3D TESTS PASSED.\n');
end

function safeDelete(fpath)
    if exist(fpath, 'file')
        delete(fpath);
    end
end
