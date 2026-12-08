function data = c3d_read_2gb_optimized(filename, verbose)
%C3D_READ_2GB_OPTIMIZED Memory-conscious C3D binary reader for multi-gigabyte files.
%   DATA = C3D_READ_2GB_OPTIMIZED(FILENAME) streams frame records directly into
%   preallocated single/uint8 arrays so large C3D acquisitions (up to 2+ GB) can be
%   loaded without holding large intermediate chunk buffers in RAM.
%
%   DATA = C3D_READ_2GB_OPTIMIZED(FILENAME, VERBOSE) prints header diagnostics
%   when VERBOSE is true (default: false).

    if nargin < 2 || isempty(verbose)
        verbose = false;
    end

    fid = fopen(filename, 'r', 'l');
    if fid == -1
        error('c3d_read_2gb_optimized:FileOpenError', 'Cannot open file: %s', filename);
    end

    % 1. Header preamble and processor detection
    try
        fseek(fid, 0, 'bof');
        NrecordFirstParameterblock = fread(fid, 1, 'uint8');
        key = fread(fid, 1, 'uint8');
        if isempty(key) || key ~= 80
            error('c3d_read_2gb_optimized:InvalidFormat', 'Invalid C3D file format.');
        end

        fseek(fid, 512 * (NrecordFirstParameterblock - 1) + 3, 'bof');
        proctype = fread(fid, 1, 'uint8') - 83;
        if proctype == 2
            fclose(fid);
            fid = fopen(filename, 'r', 'd'); % DEC VAX format
        elseif proctype == 3
            fclose(fid);
            fid = fopen(filename, 'r', 'b'); % Big-endian IEEE format
        end
    catch err
        closeIfOpen(fid);
        rethrow(err);
    end
    cleanupObj = onCleanup(@() closeIfOpen(fid)); %#ok<NASGU>

    % 2. Standard header fields
    fseek(fid, 2, 'bof');
    nMarkers = double(fread(fid, 1, 'uint16'));
    nAnalogSamples = double(fread(fid, 1, 'uint16'));
    startFrame = double(fread(fid, 1, 'uint16'));
    endFrame = double(fread(fid, 1, 'uint16'));
    fread(fid, 1, 'uint16'); % MaxInterpolationGap (unused)
    scale = double(fread(fid, 1, 'float32'));
    dataStart = double(fread(fid, 1, 'uint16'));
    analogPerFrame = double(fread(fid, 1, 'uint16'));
    frameRate = double(fread(fid, 1, 'float32'));
    analogFrameRate = frameRate * analogPerFrame;

    nFrames = endFrame - startFrame + 1;
    if analogPerFrame > 0
        nAnalogChannels = nAnalogSamples / analogPerFrame;
    else
        nAnalogChannels = 0;
    end

    if verbose
        fprintf('C3D 2GB Reader: nMarkers=%d, nFrames=%d, nAnalogChannels=%d, scale=%.6g\n', ...
            nMarkers, nFrames, nAnalogChannels, scale);
    end

    % 3. Single-pass preallocation (low memory footprint)
    if nMarkers > 0
        data.markers = zeros(nFrames, nMarkers, 3, 'single');
        data.cameraInfo = zeros(nFrames, nMarkers, 'uint8');
        data.residualError = zeros(nFrames, nMarkers, 'single');
    else
        data.markers = [];
        data.cameraInfo = [];
        data.residualError = [];
    end

    if nAnalogChannels > 0
        data.analog = zeros(nFrames * analogPerFrame, nAnalogChannels, 'single');
    else
        data.analog = [];
    end

    % 4. Frame-by-frame streaming read
    fseek(fid, (dataStart - 1) * 512, 'bof');

    for i = 1:nFrames
        if nMarkers > 0
            if scale < 0
                rawBlock = fread(fid, [4, nMarkers], 'float32');
                if size(rawBlock, 2) ~= nMarkers
                    error('c3d_read_2gb_optimized:ReadError', 'Unexpected EOF reading float markers at frame %d.', i);
                end
                coords = single(rawBlock(1:3, :)');
                residCamera = rawBlock(4, :);
                invalidMask = residCamera(:) < 0;
                coords(invalidMask, :) = NaN;

                camMask = uint8(max(0, fix(residCamera / 256)));
                resid = single((residCamera - double(camMask) * 256) * abs(scale));
                resid(invalidMask) = NaN;

                data.markers(i, :, :) = reshape(coords, [1, nMarkers, 3]);
                data.cameraInfo(i, :) = camMask;
                data.residualError(i, :) = resid;
            else
                rawBlock = fread(fid, [4, nMarkers], 'int16');
                if size(rawBlock, 2) ~= nMarkers
                    error('c3d_read_2gb_optimized:ReadError', 'Unexpected EOF reading int16 markers at frame %d.', i);
                end
                coords = single(rawBlock(1:3, :)') * single(scale);

                w4 = typecast(int16(rawBlock(4, :)), 'uint16');
                camMask = uint8(bitshift(w4, -8));
                resByte = typecast(uint8(bitand(w4, uint16(255))), 'int8');
                resid = single(resByte(:)') * single(abs(scale));

                invalidMask = (resByte(:) < 0) | all(rawBlock(1:3, :) == 0, 1)';
                coords(invalidMask, :) = NaN;
                resid(resByte(:)' < 0) = NaN;

                data.markers(i, :, :) = reshape(coords, [1, nMarkers, 3]);
                data.cameraInfo(i, :) = camMask;
                data.residualError(i, :) = resid;
            end
        end

        if nAnalogChannels > 0
            if scale < 0
                analogBlock = fread(fid, [nAnalogChannels, analogPerFrame], 'float32');
            else
                analogBlock = fread(fid, [nAnalogChannels, analogPerFrame], 'int16');
            end
            if size(analogBlock, 2) ~= analogPerFrame
                error('c3d_read_2gb_optimized:ReadError', 'Unexpected EOF reading analog data at frame %d.', i);
            end
            analogStart = (i - 1) * analogPerFrame + 1;
            analogEnd = i * analogPerFrame;
            data.analog(analogStart:analogEnd, :) = single(analogBlock');
        end
    end

    % 5. Metadata
    data.frameRate = frameRate;
    data.analogFrameRate = analogFrameRate;
    data.startFrame = startFrame;
    data.endFrame = endFrame;
    data.nMarkers = nMarkers;
    data.nAnalogChannels = nAnalogChannels;
    data.filename = filename;
    data.scale = scale;
end

function closeIfOpen(fid)
    if fid ~= -1 && ~isempty(fopen(fid))
        fclose(fid);
    end
end
